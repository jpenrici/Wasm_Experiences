// Driver for Sample_02_Embind. It runs unchanged under Node (tools/node/host.mjs)
// and in the browser (tools/web/index.html): both call run(module, log) with the
// instantiated Emscripten module and a function that prints one line.

export async function run(module, log) {
  const section = (title) => log(`--- ${title} ---`);

  section("functions and strings");
  log(`add(2, 3) = ${module.add(2, 3)}`);
  log(module.greet("Wasm"));
  log(`byte_length("olá") = ${module.byte_length("olá")}`);

  section("arrays and vectors");
  log(`mean([1, 2, 3, 4]) = ${module.mean([1, 2, 3, 4])}`);
  const primes = module.primes_up_to(30);
  const values = [];
  for (let index = 0; index < primes.size(); index++) {
    values.push(primes.get(index));
  }
  log(`primes_up_to(30) = ${values.join(" ")}`);
  primes.delete(); // handles to C++ objects are not garbage collected

  section("value objects and enums");
  const moved = module.translate({ x: 1, y: 2 }, 10, -5);
  log(`translate({x: 1, y: 2}, 10, -5) = ${JSON.stringify(moved)}`);
  log(`color_name(Green) = ${module.color_name(module.Color.Green)}`);
  log(
    `next_color(Blue) = ${module.color_name(module.next_color(module.Color.Blue))}`,
  );

  section("classes and lifetime");
  log(`live instances before = ${module.Counter.live_instances()}`);
  const counter = new module.Counter(10);
  counter.step = 5;
  counter.increment();
  counter.increment();
  log(`value = ${counter.value()}, step = ${counter.step}`);
  log(`live instances while alive = ${module.Counter.live_instances()}`);
  counter.delete();
  log(`isDeleted = ${counter.isDeleted()}`);
  log(`live instances after delete = ${module.Counter.live_instances()}`);
  try {
    counter.value();
  } catch (error) {
    log(`use after delete -> ${error.name}`);
  }

  section("calling JavaScript from C++");
  log(`sum_with(i => i * i, 4) = ${module.sum_with((i) => i * i, 4)}`);
  log(`js_sqrt(16) = ${module.js_sqrt(16)}`);
  log(
    `make_report("ada", 72) = ${JSON.stringify(module.make_report("ada", 72))}`,
  );

  const host =
    typeof process !== "undefined" && process.versions?.node
      ? "node"
      : "browser";
  log(`[env] host = ${host}`);
  log(`[env] emscripten = ${module.emscripten_version()}`);
}
