// HelloWorld: the smallest lab experiment.
//
// Output has two parts:
//  * deterministic lines, compared across toolchains by "run.pl compare";
//  * "[env]" lines describing the build environment. They legitimately differ
//    between native and WebAssembly, so the comparison ignores them.
#include <iostream>
#include <ranges>
#include <string>
#include <string_view>
#include <version>

#if defined(__cpp_lib_format)
#include <format>
#endif

#if defined(__EMSCRIPTEN__)
#include <emscripten/version.h> // defines __EMSCRIPTEN_major__/minor__/tiny__
#endif

namespace {

constexpr long long square(long long value)
{
    return value * value;
}

auto describe_sum(int count, long long total) -> std::string
{
#if defined(__cpp_lib_format)
    return std::format("sum of the first {} squares = {}", count, total);
#else
    return "sum of the first " + std::to_string(count) + " squares = " + std::to_string(total);
#endif
}

auto compiler_name() -> std::string
{
#if defined(__EMSCRIPTEN__)
    return "Emscripten " + std::to_string(__EMSCRIPTEN_major__) + '.' + std::to_string(__EMSCRIPTEN_minor__) + '.' + std::to_string(__EMSCRIPTEN_tiny__);
#elif defined(__clang__)
    return "Clang " + std::to_string(__clang_major__) + '.' + std::to_string(__clang_minor__) + '.' + std::to_string(__clang_patchlevel__);
#elif defined(__GNUC__)
    return "GCC " + std::to_string(__GNUC__) + '.' + std::to_string(__GNUC_MINOR__) + '.' + std::to_string(__GNUC_PATCHLEVEL__);
#else
    return "unknown compiler";
#endif
}

void print_environment()
{
#if defined(__wasm32__)
    constexpr std::string_view platform = "wasm32";
#else
    constexpr std::string_view platform = "native";
#endif
    std::cout << "[env] compiler      = " << compiler_name() << '\n'
              << "[env] __cplusplus   = " << __cplusplus << '\n'
              << "[env] platform      = " << platform << '\n'
              << "[env] sizeof(void*) = " << sizeof(void*) << '\n'
              << "[env] sizeof(long)  = " << sizeof(long) << '\n';
}

} // namespace

auto main(int argc, char** argv) -> int
{
    const std::string_view audience = argc > 1 ? argv[1] : "the Wasm Lab";
    std::cout << "Hello from " << audience << "!\n";

    // C++20 ranges: squares of 1..10, keeping the even ones.
    auto even_squares = std::views::iota(1, 11) | std::views::transform([](int value) { return square(value); }) | std::views::filter([](long long value) { return value % 2 == 0; });
    std::cout << "even squares of 1..10:";
    for (long long value : even_squares) {
        std::cout << ' ' << value;
    }
    std::cout << '\n';

    long long total = 0;
    for (int value : std::views::iota(1, 11)) {
        total += square(value);
    }
    std::cout << describe_sum(10, total) << '\n';

    print_environment();
    return 0;
}
