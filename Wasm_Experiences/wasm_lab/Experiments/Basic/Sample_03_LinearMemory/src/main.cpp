// Sample_03: linear memory and pointers, with guard rails.
//
// A WebAssembly module has a single linear memory: a flat byte array shared by
// C++ and JavaScript. A "pointer" crossing the boundary is just an offset into
// it, and nothing stops JS from reading or writing any offset. This sample keeps
// raw pointers out of the interface as much as possible:
//
//  * C++ owns every allocation through smart pointers (std::unique_ptr). JS never
//    calls malloc or free: it asks for a buffer and receives an opaque handle.
//  * Handles carry a generation counter, so a released (or reused) handle is
//    rejected instead of silently aliasing another buffer.
//  * Every buffer is surrounded by guard zones. A caller that writes out of
//    bounds is detected, and the damaged buffer refuses to be processed.
//  * Everything coming from JS (handles, lengths) is validated again here, and
//    the bytes are untrusted data: UTF-8 is verified, never assumed.
//  * No function throws: each one returns a status code.
#include <emscripten/emscripten.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <expected>
#include <memory>
#include <ranges>
#include <span>
#include <vector>

namespace {

enum class Status : std::int32_t {
    Ok = 0,
    InvalidHandle = -1,
    InvalidArgument = -2,
    TooLarge = -3,
    OutOfBounds = -4,
    GuardViolated = -5,
    LimitReached = -6,
    NotText = -7,
};

constexpr std::int32_t code(Status status) {
    return static_cast<std::int32_t>(status);
}

constexpr std::uint32_t kMaxCapacity = 1U << 20;      // per buffer: 1 MiB
constexpr std::size_t kMaxHandles = 64;               // live buffers (index fits 8 bits)
constexpr std::size_t kMaxTotalBytes = 64U << 20;     // all live payloads: 64 MiB
constexpr std::uint32_t kMaxGeneration = 0x7FFFFF;    // keeps handles positive 32-bit ints
constexpr std::size_t kGuardSize = 16;                // a multiple of 16: the payload keeps the allocation's alignment
constexpr std::uint8_t kGuardPattern = 0xA5;

// A payload surrounded by guard zones, owned through a unique_ptr:
//   [ guard | payload ... | guard ]
class GuardedBuffer {
public:
    explicit GuardedBuffer(std::uint32_t capacity)
        : capacity_(capacity),
          // make_unique<T[]> value-initializes: the payload starts zeroed.
          storage_(std::make_unique<std::uint8_t[]>(kGuardSize + capacity + kGuardSize)) {
        std::ranges::fill(std::span{storage_.get(), kGuardSize}, kGuardPattern);
        std::ranges::fill(std::span{storage_.get() + kGuardSize + capacity_, kGuardSize}, kGuardPattern);
    }

    GuardedBuffer(const GuardedBuffer&) = delete;
    GuardedBuffer& operator=(const GuardedBuffer&) = delete;

    std::uint32_t capacity() const { return capacity_; }
    std::uint32_t size() const { return size_; }

    // Offset of the payload inside the linear memory (what JS sees as a "pointer").
    std::uint32_t address() const {
        return static_cast<std::uint32_t>(reinterpret_cast<std::uintptr_t>(storage_.get() + kGuardSize));
    }

    // Marks how many payload bytes are valid; refuses anything beyond the capacity.
    bool commit(std::uint32_t size) {
        if (size > capacity_) {
            return false;
        }
        size_ = size;
        return true;
    }

    std::span<std::uint8_t> committed() { return {storage_.get() + kGuardSize, size_}; }
    std::span<const std::uint8_t> committed() const { return {storage_.get() + kGuardSize, size_}; }

    bool guards_intact() const {
        const std::span<const std::uint8_t> front{storage_.get(), kGuardSize};
        const std::span<const std::uint8_t> back{storage_.get() + kGuardSize + capacity_, kGuardSize};
        const auto untouched = [](std::uint8_t byte) { return byte == kGuardPattern; };
        return std::ranges::all_of(front, untouched) && std::ranges::all_of(back, untouched);
    }

private:
    std::uint32_t capacity_;
    std::uint32_t size_ = 0;
    std::unique_ptr<std::uint8_t[]> storage_;
};

// Owns all buffers. A handle is (generation << 8) | slot index: positive, opaque
// to JS, and invalid as soon as its slot is released (the generation moves on).
class Registry {
public:
    std::expected<std::int32_t, Status> create(std::uint32_t capacity) {
        if (capacity == 0) {
            return std::unexpected(Status::InvalidArgument);
        }
        if (capacity > kMaxCapacity) {
            return std::unexpected(Status::TooLarge);
        }
        if (live_bytes_ + capacity > kMaxTotalBytes) {
            return std::unexpected(Status::LimitReached);
        }

        const auto free_slot = std::ranges::find_if(slots_, [](const Slot& slot) { return !slot.buffer; });
        auto index = static_cast<std::size_t>(free_slot - slots_.begin());
        if (index == slots_.size()) {
            if (slots_.size() == kMaxHandles) {
                return std::unexpected(Status::LimitReached);
            }
            slots_.emplace_back();
        }

        Slot& slot = slots_[index];
        slot.buffer = std::make_unique<GuardedBuffer>(capacity);
        live_bytes_ += capacity;
        ++live_handles_;
        return static_cast<std::int32_t>((slot.generation << 8) | index);
    }

    // Non-owning pointer to the buffer behind a handle, or why there is none.
    std::expected<GuardedBuffer*, Status> lookup(std::int32_t handle) {
        if (handle <= 0) {
            return std::unexpected(Status::InvalidHandle);
        }
        const auto index = static_cast<std::size_t>(handle & 0xFF);
        const auto generation = static_cast<std::uint32_t>(handle) >> 8;
        if (index >= slots_.size() || !slots_[index].buffer || slots_[index].generation != generation) {
            return std::unexpected(Status::InvalidHandle);
        }
        return slots_[index].buffer.get();
    }

    Status release(std::int32_t handle) {
        const auto found = lookup(handle);
        if (!found) {
            return found.error();
        }
        Slot& slot = slots_[static_cast<std::size_t>(handle & 0xFF)];
        live_bytes_ -= slot.buffer->capacity();
        --live_handles_;
        slot.buffer.reset();  // the unique_ptr frees the memory
        slot.generation = slot.generation % kMaxGeneration + 1;  // old handles die here
        return Status::Ok;
    }

    std::int32_t live_handles() const { return static_cast<std::int32_t>(live_handles_); }
    std::int32_t live_bytes() const { return static_cast<std::int32_t>(live_bytes_); }

private:
    struct Slot {
        std::unique_ptr<GuardedBuffer> buffer;
        std::uint32_t generation = 1;
    };

    std::vector<Slot> slots_;
    std::size_t live_handles_ = 0;
    std::size_t live_bytes_ = 0;
};

Registry& registry() {
    static Registry instance;
    return instance;
}

// Looks the handle up and refuses to touch a buffer whose guard zones were overwritten.
std::expected<GuardedBuffer*, Status> checked_buffer(std::int32_t handle) {
    auto found = registry().lookup(handle);
    if (found && !(*found)->guards_intact()) {
        return std::unexpected(Status::GuardViolated);
    }
    return found;
}

// Strict UTF-8 (RFC 3629): rejects overlong forms, surrogates and values above U+10FFFF.
bool is_valid_utf8(std::span<const std::uint8_t> bytes) {
    std::size_t index = 0;
    while (index < bytes.size()) {
        const std::uint8_t lead = bytes[index];
        if (lead < 0x80) {
            ++index;
            continue;
        }
        std::size_t length = 0;
        std::uint32_t minimum = 0;
        std::uint32_t codepoint = 0;
        if ((lead & 0xE0) == 0xC0) {
            length = 2, minimum = 0x80, codepoint = lead & 0x1F;
        } else if ((lead & 0xF0) == 0xE0) {
            length = 3, minimum = 0x800, codepoint = lead & 0x0F;
        } else if ((lead & 0xF8) == 0xF0) {
            length = 4, minimum = 0x10000, codepoint = lead & 0x07;
        } else {
            return false;
        }
        if (bytes.size() - index < length) {
            return false;
        }
        for (std::size_t offset = 1; offset < length; ++offset) {
            const std::uint8_t next = bytes[index + offset];
            if ((next & 0xC0) != 0x80) {
                return false;
            }
            codepoint = (codepoint << 6) | (next & 0x3F);
        }
        if (codepoint < minimum || codepoint > 0x10FFFF || (codepoint >= 0xD800 && codepoint <= 0xDFFF)) {
            return false;
        }
        index += length;
    }
    return true;
}

std::int32_t count_words(std::span<const std::uint8_t> text) {
    std::int32_t words = 0;
    bool in_word = false;
    for (const std::uint8_t byte : text) {
        const bool space = byte == ' ' || byte == '\t' || byte == '\n' || byte == '\r';
        if (!space && !in_word) {
            ++words;
        }
        in_word = !space;
    }
    return words;
}

std::uint32_t fnv1a(std::span<const std::uint8_t> bytes) {
    std::uint32_t hash = 2166136261U;
    for (const std::uint8_t byte : bytes) {
        hash ^= byte;
        hash *= 16777619U;
    }
    return hash;
}

}  // namespace

// ---- C ABI ---------------------------------------------------------------
// Every function returns a value >= 0 on success or a negative Status code.
// Arguments are plain integers: handles, sizes, never JS-allocated pointers.

extern "C" {

EMSCRIPTEN_KEEPALIVE std::int32_t lab_create(std::int32_t capacity) {
    if (capacity <= 0) {
        return code(Status::InvalidArgument);
    }
    const auto created = registry().create(static_cast<std::uint32_t>(capacity));
    return created ? *created : code(created.error());
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_release(std::int32_t handle) {
    return code(registry().release(handle));
}

// Offset of the payload in linear memory, or 0 (never a valid payload address).
EMSCRIPTEN_KEEPALIVE std::uint32_t lab_data_address(std::int32_t handle) {
    const auto found = registry().lookup(handle);
    return found ? (*found)->address() : 0;
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_capacity(std::int32_t handle) {
    const auto found = registry().lookup(handle);
    return found ? static_cast<std::int32_t>((*found)->capacity()) : code(found.error());
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_size(std::int32_t handle) {
    const auto found = registry().lookup(handle);
    return found ? static_cast<std::int32_t>((*found)->size()) : code(found.error());
}

// After JS copied bytes into the payload, declares how many of them are valid.
EMSCRIPTEN_KEEPALIVE std::int32_t lab_commit(std::int32_t handle, std::int32_t length) {
    if (length < 0) {
        return code(Status::InvalidArgument);
    }
    const auto found = checked_buffer(handle);
    if (!found) {
        return code(found.error());
    }
    return code((*found)->commit(static_cast<std::uint32_t>(length)) ? Status::Ok : Status::OutOfBounds);
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_guard_check(std::int32_t handle) {
    const auto found = registry().lookup(handle);
    if (!found) {
        return code(found.error());
    }
    return code((*found)->guards_intact() ? Status::Ok : Status::GuardViolated);
}

// 1 when the committed bytes are valid UTF-8, 0 when they are not.
EMSCRIPTEN_KEEPALIVE std::int32_t lab_validate_utf8(std::int32_t handle) {
    const auto found = checked_buffer(handle);
    return found ? static_cast<std::int32_t>(is_valid_utf8((*found)->committed())) : code(found.error());
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_count_words(std::int32_t handle) {
    const auto found = checked_buffer(handle);
    if (!found) {
        return code(found.error());
    }
    if (!is_valid_utf8((*found)->committed())) {
        return code(Status::NotText);
    }
    return count_words((*found)->committed());
}

// FNV-1a masked to 31 bits, so that negative values can only mean errors.
EMSCRIPTEN_KEEPALIVE std::int32_t lab_checksum(std::int32_t handle) {
    const auto found = checked_buffer(handle);
    return found ? static_cast<std::int32_t>(fnv1a((*found)->committed()) & 0x7FFFFFFFU) : code(found.error());
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_reverse(std::int32_t handle) {
    const auto found = checked_buffer(handle);
    if (!found) {
        return code(found.error());
    }
    std::ranges::reverse((*found)->committed());
    return code(Status::Ok);
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_live_handles() {
    return registry().live_handles();
}

EMSCRIPTEN_KEEPALIVE std::int32_t lab_live_bytes() {
    return registry().live_bytes();
}

}  // extern "C"
