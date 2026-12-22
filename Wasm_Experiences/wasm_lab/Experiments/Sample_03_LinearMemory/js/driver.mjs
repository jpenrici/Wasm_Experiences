// Driver for Sample_03_LinearMemory. Runs unchanged under Node (tools/node/host.mjs)
// and in the browser (tools/web/index.html): both call run(module, log).
//
// The C++ side hands out opaque handles. GuardedBuffer below is the only place
// that touches the raw linear memory (module.HEAPU8), and it checks every value
// before it crosses into Wasm and every status code that comes back.

// Must mirror Status and kMaxCapacity in src/main.cpp.
const STATUS_NAMES = new Map([
  [0, "Ok"],
  [-1, "InvalidHandle"],
  [-2, "InvalidArgument"],
  [-3, "TooLarge"],
  [-4, "OutOfBounds"],
  [-5, "GuardViolated"],
  [-6, "LimitReached"],
  [-7, "NotText"],
]);
const GUARD_VIOLATED = -5;
const MAX_CAPACITY = 1 << 20;

const statusName = (code) => STATUS_NAMES.get(code) ?? `Unknown(${code})`;

class WasmStatusError extends Error {
  constructor(operation, code) {
    super(`${operation} failed: ${statusName(code)}`);
    this.name = "WasmStatusError";
    this.code = code;
  }
}

// Negative values are error codes; anything else is a result.
function check(operation, value) {
  if (value < 0) throw new WasmStatusError(operation, value);
  return value;
}

class GuardedBuffer {
  #module;
  #handle;
  #capacity;
  #released = false;

  constructor(module, handle, capacity) {
    this.#module = module;
    this.#handle = handle;
    this.#capacity = capacity;
  }

  static create(module, capacity) {
    if (
      !Number.isInteger(capacity) ||
      capacity < 1 ||
      capacity > MAX_CAPACITY
    ) {
      throw new RangeError(`capacity must be an integer in 1..${MAX_CAPACITY}`);
    }
    return new GuardedBuffer(
      module,
      check("create", module._lab_create(capacity)),
      capacity,
    );
  }

  get rawHandle() {
    return this.#handle;
  }
  get capacity() {
    return this.#capacity;
  }

  // Offset of the payload in linear memory. Exposed only so the demo can play
  // the part of a buggy caller; normal code never needs it.
  get address() {
    this.#assertAlive();
    const address = this.#module._lab_data_address(this.#handle) >>> 0;
    if (address === 0) throw new WasmStatusError("address", -1);
    return address;
  }

  write(bytes) {
    this.#assertAlive();
    if (!(bytes instanceof Uint8Array))
      throw new TypeError("write() needs a Uint8Array");
    if (bytes.length > this.#capacity) {
      throw new RangeError(
        `${bytes.length} bytes do not fit in a ${this.#capacity}-byte buffer`,
      );
    }
    // Read module.HEAPU8 afresh on every use (after any call into Wasm): memory
    // growth replaces, and detaches, the previous view.
    const address = this.address;
    this.#module.HEAPU8.set(bytes, address);
    check("commit", this.#module._lab_commit(this.#handle, bytes.length));
  }

  // Returns a copy; a view into linear memory must never outlive the call.
  read() {
    this.#assertAlive();
    const size = check("size", this.#module._lab_size(this.#handle));
    const address = this.address;
    return this.#module.HEAPU8.slice(address, address + size);
  }

  isValidUtf8() {
    return this.#call("validate_utf8") === 1;
  }
  countWords() {
    return this.#call("count_words");
  }
  checksum() {
    return this.#call("checksum");
  }
  reverse() {
    this.#call("reverse");
  }

  guardsIntact() {
    this.#assertAlive();
    const code = this.#module._lab_guard_check(this.#handle);
    if (code === 0) return true;
    if (code === GUARD_VIOLATED) return false;
    throw new WasmStatusError("guard_check", code);
  }

  release() {
    if (this.#released) return;
    check("release", this.#module._lab_release(this.#handle));
    this.#released = true;
  }

  #call(name) {
    this.#assertAlive();
    return check(name, this.#module[`_lab_${name}`](this.#handle));
  }

  #assertAlive() {
    if (this.#released) throw new Error("buffer already released");
  }
}

// Independent JS implementation of the C++ checksum (FNV-1a, masked to 31 bits).
function fnv1aReference(bytes) {
  let hash = 0x811c9dc5;
  for (const byte of bytes) {
    hash ^= byte;
    hash = Math.imul(hash, 0x01000193);
  }
  return (hash >>> 0) & 0x7fffffff;
}

export async function run(module, log) {
  const section = (title) => log(`--- ${title} ---`);
  const encoder = new TextEncoder();
  const decoder = new TextDecoder();
  const attempt = (label, action) => {
    try {
      log(`${label} -> ${action()}`);
    } catch (error) {
      log(`${label} -> ${error.name}: ${error.message}`);
    }
  };

  section("handles instead of pointers");
  log(`live handles before = ${module._lab_live_handles()}`);
  const buffer = GuardedBuffer.create(module, 64);
  log(
    `live handles = ${module._lab_live_handles()}, live bytes = ${module._lab_live_bytes()}`,
  );

  section("write, validate, process");
  const text = "hello linear memory world";
  buffer.write(encoder.encode(text));
  log(`wrote ${text.length} bytes: "${decoder.decode(buffer.read())}"`);
  log(`valid UTF-8 = ${buffer.isValidUtf8()}`);
  log(`words = ${buffer.countWords()}`);
  const checksum = buffer.checksum();
  log(
    `checksum = 0x${checksum.toString(16)} (matches the JS reference: ${checksum === fnv1aReference(encoder.encode(text))})`,
  );
  buffer.write(encoder.encode("abcdef"));
  buffer.reverse();
  log(`reversed in place: "${decoder.decode(buffer.read())}"`);

  section("sanitizing in JS, before crossing into Wasm");
  attempt('write("text")', () => buffer.write("text"));
  attempt("write 65 bytes into 64", () => buffer.write(new Uint8Array(65)));
  attempt("create(0)", () => GuardedBuffer.create(module, 0));
  attempt(`create(${MAX_CAPACITY + 1})`, () =>
    GuardedBuffer.create(module, MAX_CAPACITY + 1),
  );

  section("validating again in C++ (bypassing the facade)");
  log(
    `_lab_commit(handle, capacity + 1) -> ${statusName(module._lab_commit(buffer.rawHandle, 65))}`,
  );
  log(`_lab_commit(-1, 0) -> ${statusName(module._lab_commit(-1, 0))}`);
  log(`_lab_create(0) -> ${statusName(module._lab_create(0))}`);
  log(`_lab_create(1 << 30) -> ${statusName(module._lab_create(1 << 30))}`);
  log(`_lab_create(2 ** 31) -> ${statusName(module._lab_create(2 ** 31))}`);

  section("text or binary");
  buffer.write(new Uint8Array([0xc3, 0x28]));
  log(`bytes C3 28 are valid UTF-8 = ${buffer.isValidUtf8()}`);
  attempt("countWords()", () => buffer.countWords());

  section("stale handles");
  const oldHandle = buffer.rawHandle;
  buffer.release();
  log(`released, live handles = ${module._lab_live_handles()}`);
  log(
    `second release of the same handle -> ${statusName(module._lab_release(oldHandle))}`,
  );
  log(`use after release -> ${statusName(module._lab_size(oldHandle))}`);
  const replacement = GuardedBuffer.create(module, 64);
  log(
    `slot reused, new handle differs = ${replacement.rawHandle !== oldHandle}`,
  );
  log(
    `old handle on the reused slot -> ${statusName(module._lab_size(oldHandle))}`,
  );
  replacement.release();

  section("guard zones");
  const victim = GuardedBuffer.create(module, 16);
  victim.write(encoder.encode("0123456789abcdef"));
  log(`guards intact = ${victim.guardsIntact()}`);
  module.HEAPU8[victim.address + victim.capacity] = 0x41; // buggy caller: one byte past the end
  log(
    `after writing 1 byte past the end, guards intact = ${victim.guardsIntact()}`,
  );
  attempt("checksum()", () => victim.checksum());
  victim.release();
  const underflow = GuardedBuffer.create(module, 16);
  module.HEAPU8[underflow.address - 1] = 0x00; // buggy caller: one byte before the start
  log(
    `after writing 1 byte before the start, guards intact = ${underflow.guardsIntact()}`,
  );
  underflow.release();
  log(
    `damaged buffers were still released, live handles = ${module._lab_live_handles()}`,
  );

  section("limits");
  const many = [];
  for (let index = 0; index < 64; index++)
    many.push(GuardedBuffer.create(module, 64));
  log(`created ${many.length} buffers`);
  log(`one more -> ${statusName(module._lab_create(64))}`);
  many.forEach((item) => item.release());
  log(`released all, live handles = ${module._lab_live_handles()}`);

  section("memory growth detaches views");
  const before = module.HEAPU8;
  const sizeBefore = before.byteLength;
  const big = [];
  for (let index = 0; index < 20; index++)
    big.push(GuardedBuffer.create(module, MAX_CAPACITY));
  log(
    `allocated ${big.length} x 1 MiB, live bytes = ${module._lab_live_bytes()}`,
  );
  log(`the old HEAPU8 view is detached = ${before.byteLength === 0}`);
  log(`a fresh HEAPU8 is larger = ${module.HEAPU8.byteLength > sizeBefore}`);
  big.forEach((item) => item.release());
  log(
    `released all, live handles = ${module._lab_live_handles()}, live bytes = ${module._lab_live_bytes()}`,
  );

  const host =
    typeof process !== "undefined" && process.versions?.node
      ? "node"
      : "browser";
  const probe = GuardedBuffer.create(module, 16);
  log(`[env] host = ${host}`);
  log(`[env] initial memory = ${sizeBefore} bytes`);
  log(`[env] payload address % 16 = ${probe.address % 16}`);
  probe.release();
}
