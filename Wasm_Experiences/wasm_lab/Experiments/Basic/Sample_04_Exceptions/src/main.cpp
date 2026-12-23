// Sample_04: C++ exceptions, native and WebAssembly.
//
// Every line printed before the "[env]" ones is deterministic, so "run.pl compare"
// checks that all toolchains behave the same: same unwinding order, same catch
// clauses selected, same relocation strategy in std::vector. Messages of standard
// library exceptions (out_of_range, ...) are NOT printed on purpose: their text
// differs between libstdc++ and libc++.
//
// Emscripten disables exceptions by default: a throw aborts the program with
// "exception catching is not enabled". The CMakeLists opts in with EXCEPTIONS
// (-fwasm-exceptions, the WebAssembly exception handling proposal).
#include <chrono>
#include <exception>
#include <expected>
#include <iostream>
#include <stdexcept>
#include <string>
#include <string_view>
#include <type_traits>
#include <utility>
#include <vector>

namespace {

class ParseError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

class ConfigError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

// ---- parsing, once with exceptions ... ---------------------------------------

int parse_digit(char symbol) {
    if (symbol < '0' || symbol > '9') {
        throw ParseError(std::string("not a digit: '") + symbol + "'");
    }
    return symbol - '0';
}

int parse_number(std::string_view text) {
    if (text.empty()) {
        throw ParseError("empty input");
    }
    if (text.size() > 6) {
        throw std::out_of_range("too many digits");
    }
    int value = 0;
    for (const char symbol : text) {
        value = value * 10 + parse_digit(symbol);
    }
    return value;
}

// ---- ... and once with std::expected (errors as values) ----------------------

enum class Failure { Empty, TooLong, BadDigit, OutOfRange };

std::string_view describe(Failure failure) {
    switch (failure) {
        case Failure::Empty: return "Empty";
        case Failure::TooLong: return "TooLong";
        case Failure::BadDigit: return "BadDigit";
        case Failure::OutOfRange: return "OutOfRange";
    }
    return "Unknown";
}

std::expected<int, Failure> parse_checked(std::string_view text) {
    if (text.empty()) {
        return std::unexpected(Failure::Empty);
    }
    if (text.size() > 6) {
        return std::unexpected(Failure::TooLong);
    }
    int value = 0;
    for (const char symbol : text) {
        if (symbol < '0' || symbol > '9') {
            return std::unexpected(Failure::BadDigit);
        }
        value = value * 10 + (symbol - '0');
    }
    return value;
}

std::expected<int, Failure> limit_to_hundred(int value) {
    if (value > 100) {
        return std::unexpected(Failure::OutOfRange);
    }
    return value;
}

// ---- RAII and stack unwinding ----------------------------------------------

class Tracer {
public:
    explicit Tracer(std::string name) : name_(std::move(name)) { std::cout << "  + " << name_ << '\n'; }
    ~Tracer() { std::cout << "  - " << name_ << '\n'; }
    Tracer(const Tracer&) = delete;
    Tracer& operator=(const Tracer&) = delete;

private:
    std::string name_;
};

void level_three() {
    Tracer tracer("level_three");
    throw ConfigError("disk full");
}

void level_two() {
    Tracer first("level_two.first");
    level_three();
    Tracer never_built("level_two.second (never built)");
}

void level_one() {
    Tracer tracer("level_one");
    level_two();
}

// ---- nested exceptions -----------------------------------------------------

void load_config(std::string_view text) {
    try {
        parse_number(text);
    } catch (...) {
        std::throw_with_nested(ConfigError("cannot load config"));
    }
}

void print_chain(const std::exception& error, int depth = 0) {
    std::cout << "  " << std::string(static_cast<std::size_t>(depth) * 2, ' ') << error.what() << '\n';
    try {
        std::rethrow_if_nested(error);
    } catch (const std::exception& inner) {
        print_chain(inner, depth + 1);
    }
}

// ---- noexcept decides between copying and moving ---------------------------

template <bool NoexceptMove>
struct Counted {
    static inline int copies = 0;
    static inline int moves = 0;

    Counted() = default;
    Counted(const Counted&) { ++copies; }
    Counted(Counted&&) noexcept(NoexceptMove) { ++moves; }
};

template <typename T>
void count_relocations(std::string_view label) {
    T::copies = 0;
    T::moves = 0;
    std::vector<T> items;
    items.reserve(2);
    items.emplace_back();
    items.emplace_back();
    items.emplace_back();  // beyond the capacity: the two existing elements are relocated
    std::cout << "  " << label << ": copies=" << T::copies << " moves=" << T::moves << '\n';
}

// ---- sections --------------------------------------------------------------

void show_throw_and_catch() {
    std::cout << "--- throw and catch ---\n";
    for (const std::string_view input : {"42", "7x", "", "1234567"}) {
        try {
            // Parse first: streaming the call inline would print the prefix before it throws.
            const int value = parse_number(input);
            std::cout << "  parse(\"" << input << "\") = " << value << '\n';
        } catch (const ParseError& error) {
            std::cout << "  parse(\"" << input << "\") -> ParseError: " << error.what() << '\n';
        } catch (const std::out_of_range&) {
            std::cout << "  parse(\"" << input << "\") -> std::out_of_range\n";
        }
    }
}

void show_unwinding() {
    std::cout << "--- stack unwinding runs the destructors ---\n";
    try {
        level_one();
    } catch (const ConfigError& error) {
        std::cout << "  caught ConfigError: " << error.what() << '\n';
    }
}

void show_nested() {
    std::cout << "--- nested exceptions ---\n";
    try {
        load_config("9z");
    } catch (const ConfigError& error) {
        print_chain(error);
    }
}

void show_exception_ptr() {
    std::cout << "--- exception_ptr: carrying an error somewhere else ---\n";
    std::exception_ptr captured;
    try {
        parse_number("");
    } catch (...) {
        captured = std::current_exception();
    }
    std::cout << std::boolalpha << "  captured = " << (captured != nullptr) << '\n';
    try {
        std::rethrow_exception(captured);
    } catch (const ParseError& error) {
        std::cout << "  rethrown later as ParseError: " << error.what() << '\n';
    }
}

void show_noexcept() {
    std::cout << "--- noexcept decides between copying and moving ---\n";
    std::cout << std::boolalpha
              << "  nothrow move constructible: " << std::is_nothrow_move_constructible_v<Counted<false>> << " / "
              << std::is_nothrow_move_constructible_v<Counted<true>> << '\n';
    count_relocations<Counted<false>>("move may throw  ");
    count_relocations<Counted<true>>("move is noexcept");
}

void show_expected() {
    std::cout << "--- errors as values: std::expected ---\n";
    for (const std::string_view input : {"42", "7x", "", "1234567", "500"}) {
        const auto result = parse_checked(input).and_then(limit_to_hundred);
        std::cout << "  \"" << input << "\" -> ";
        if (result) {
            std::cout << "ok " << *result << '\n';
        } else {
            std::cout << describe(result.error()) << '\n';
        }
    }
}

[[gnu::noinline]] void throw_parse_error() {
    throw ParseError("benchmark");
}

void show_environment() {
#if defined(__WASM_EXCEPTIONS__)
    constexpr std::string_view mechanism = "WebAssembly exception handling (-fwasm-exceptions)";
#elif defined(__EMSCRIPTEN__)
    constexpr std::string_view mechanism = "Emscripten without -fwasm-exceptions";
#else
    constexpr std::string_view mechanism = "native unwinding tables";
#endif
    std::cout << "[env] mechanism = " << mechanism << '\n';
#if defined(__cpp_exceptions)
    std::cout << "[env] __cpp_exceptions = " << __cpp_exceptions << '\n';
#endif

    // Informational only (ignored by the comparison): what one throw/catch costs here.
    constexpr int kIterations = 20000;
    int caught = 0;
    const auto start = std::chrono::steady_clock::now();
    for (int iteration = 0; iteration < kIterations; ++iteration) {
        try {
            throw_parse_error();
        } catch (const ParseError&) {
            ++caught;
        }
    }
    const auto elapsed = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - start);
    std::cout << "[env] " << caught << " throw/catch pairs took " << elapsed.count() << " us\n";
}

}  // namespace

int main() {
    show_throw_and_catch();
    show_unwinding();
    show_nested();
    show_exception_ptr();
    show_noexcept();
    show_expected();
    show_environment();
    return 0;
}
