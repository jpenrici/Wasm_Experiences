// Sample_01: std::format (C++20) and std::print (C++23).
//
// The manifest declares `requires = format, print`, so this code uses both
// facilities directly, without #if guards: run.pl skips the toolchains that
// cannot compile them. Every printed line is deterministic, so "run.pl compare"
// can check that all toolchains agree; lines starting with "[env]" describe the
// environment and are ignored by the comparison.
#include <array>
#include <cstddef>
#include <cstdio>
#include <format>
#include <iostream>
#include <iterator>
#include <print>
#include <string>
#include <string_view>
#include <version>

#define LAB_STRINGIFY_IMPL(text) #text
#define LAB_STRINGIFY(text) LAB_STRINGIFY_IMPL(text)

#if defined(__cpp_lib_format)
constexpr std::string_view format_macro = LAB_STRINGIFY(__cpp_lib_format);
#else
constexpr std::string_view format_macro = "undefined";
#endif

#if defined(__cpp_lib_print)
constexpr std::string_view print_macro = LAB_STRINGIFY(__cpp_lib_print);
#else
constexpr std::string_view print_macro = "undefined";
#endif

struct Point {
    int x = 0;
    int y = 0;
};

// A user-defined type becomes formattable by specializing std::formatter.
// - parse() accepts only "{}": a spec such as "{:>12}" is rejected at compile
//   time because it is left unconsumed. Pad through an intermediate string instead.
// - format() is a template over the context type. Writing it against
//   std::format_context only works with some entry points: libc++ uses other
//   context types for format_to_n or formatted_size, and rejects the formatter.
template <>
struct std::formatter<Point> {
    constexpr auto parse(std::format_parse_context& context) { return context.begin(); }

    template <typename FormatContext>
    auto format(const Point& point, FormatContext& context) const
    {
        return std::format_to(context.out(), "({}, {})", point.x, point.y);
    }
};

namespace {

void section(std::string_view title)
{
    std::println("--- {} ---", title);
}

void show_basics()
{
    section("basics");
    std::println("{} + {} = {}", 2, 3, 2 + 3);
    std::println("{1} before {0}", "world", "hello");
    std::println("literal braces: {{}} and {{{}}}", 42);
    std::println("bool={} char={} string_view={}", true, 'Z', std::string_view { "sv" });
}

void show_alignment()
{
    section("width, fill and alignment");
    std::println("[{:>8}] [{:<8}] [{:^8}] [{:*^9}]", "right", "left", "mid", "fill");
    std::println("[{:>{}}] width taken from an argument", "dyn", 7);
}

void show_numbers()
{
    section("numbers");
    std::println("dec={0:d} hex={0:#x} oct={0:#o} bin={0:#b}", 255);
    std::println("sign={:+} zero-padded={:06} plain={}", 42, 42, 1000000);
    std::println("fixed={:.3f} scientific={:.2e} padded=[{:10.4f}]", 3.14159265, 12345.678, 2.5);
    std::println("shortest round-trip: {} {} {}", 0.1, 1.0, 1e21);
}

void show_custom_formatter()
{
    section("user-defined formatter");
    const Point point { 3, -4 };
    std::println("point={} origin={}", point, Point {});
    std::println("padded via string: [{:>12}]", std::format("{}", point));
}

void show_output_iterators()
{
    section("format_to, format_to_n, formatted_size");
    std::string buffer;
    std::format_to(std::back_inserter(buffer), "{}-{}", "a", 1);
    std::format_to(std::back_inserter(buffer), "-{:02}", 7);
    std::println("format_to -> {}", buffer);

    std::array<char, 8> small {};
    const auto result = std::format_to_n(small.data(), small.size() - 1, "{}", "truncated text");
    const auto written = static_cast<std::size_t>(result.out - small.data());
    std::println("format_to_n wrote {} of {} chars: {}", written, result.size,
        std::string_view { small.data(), written });
    std::println("formatted_size = {}", std::formatted_size("{:>10}", "abc"));
}

void show_runtime_format()
{
    section("runtime format strings (vformat)");
    // The pattern is only known at run time, so std::vformat is needed: plain
    // std::format/std::print check their format string at compile time.
    const std::string pattern = "{} is {}";
    const std::string name = "answer";
    const int value = 42;
    std::println("{}", std::vformat(pattern, std::make_format_args(name, value)));
}

void show_print_targets()
{
    section("print and println targets");
    std::print("print has no implicit newline, ");
    std::println("println adds one");
    std::cout << "std::cout first, ";
    std::println("then println: same stdout, order preserved");
    std::println(stderr, "this line goes to stderr; the comparison ignores stderr");
}

auto standard_library_name() -> std::string
{
#if defined(_LIBCPP_VERSION)
    return std::format("libc++ {}", _LIBCPP_VERSION);
#elif defined(__GLIBCXX__)
    return std::format("libstdc++ {}", _GLIBCXX_RELEASE);
#else
    return "unknown";
#endif
}

void show_environment()
{
    std::println("[env] standard library = {}", standard_library_name());
    std::println("[env] __cpp_lib_format = {}", format_macro);
    std::println("[env] __cpp_lib_print  = {}", print_macro);
}

} // namespace

auto main() -> int
{
    show_basics();
    show_alignment();
    show_numbers();
    show_custom_formatter();
    show_output_iterators();
    show_runtime_format();
    show_print_targets();
    show_environment();
    return 0;
}
