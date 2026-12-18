// Sample_02: embind, exposing C++ functions, classes, enums and value types to
// JavaScript.
//
// There is no main(): the build is a library-style module. The JS driver
// (js/driver.mjs) instantiates it through the generated `createModule` factory
// and exercises every binding, under Node ("run.pl run") and in the browser
// ("run.pl serve").
#include <emscripten/bind.h>
#include <emscripten/val.h>
#include <emscripten/version.h>

#include <string>
#include <vector>

namespace {

// ---- plain functions and strings -------------------------------------------

int add(int left, int right)
{
    return left + right;
}

std::string greet(const std::string& name)
{
    return "Hello, " + name + "!";
}

// std::string crosses the boundary as UTF-8, so the length is counted in bytes.
int byte_length(const std::string& text)
{
    return static_cast<int>(text.size());
}

// ---- arrays and vectors ----------------------------------------------------

// A plain JS array arrives as emscripten::val and is converted by hand.
double mean(const emscripten::val& numbers)
{
    const auto values = emscripten::vecFromJSArray<double>(numbers);
    if (values.empty()) {
        return 0.0;
    }
    double total = 0.0;
    for (double value : values) {
        total += value;
    }
    return total / static_cast<double>(values.size());
}

// Returned by value, so JS receives a handle to a registered VectorInt.
std::vector<int> primes_up_to(int limit)
{
    std::vector<int> primes;
    for (int candidate = 2; candidate <= limit; ++candidate) {
        bool is_prime = true;
        for (int divisor = 2; divisor * divisor <= candidate; ++divisor) {
            if (candidate % divisor == 0) {
                is_prime = false;
                break;
            }
        }
        if (is_prime) {
            primes.push_back(candidate);
        }
    }
    return primes;
}

// ---- value objects and enums -----------------------------------------------

// Copied to and from plain JS objects: {x: 1, y: 2}.
struct Point {
    int x;
    int y;
};

Point translate(Point point, int dx, int dy)
{
    return { point.x + dx, point.y + dy };
}

enum class Color { Red,
    Green,
    Blue };

std::string color_name(Color color)
{
    switch (color) {
    case Color::Red:
        return "red";
    case Color::Green:
        return "green";
    case Color::Blue:
        return "blue";
    }
    return "unknown";
}

Color next_color(Color color)
{
    return static_cast<Color>((static_cast<int>(color) + 1) % 3);
}

// ---- a class with a JS-visible lifetime ------------------------------------

// JS owns instances created with `new` and must call .delete() on them: the
// JS garbage collector does not free C++ objects. live_instances() makes that
// visible.
class Counter {
public:
    explicit Counter(int start)
        : value_(start)
    {
        ++live_instances_;
    }
    Counter(const Counter&) = delete;
    Counter& operator=(const Counter&) = delete;
    ~Counter() { --live_instances_; }

    void increment() { value_ += step_; }
    int value() const { return value_; }
    int step() const { return step_; }
    void set_step(int step) { step_ = step; }

    static int live_instances() { return live_instances_; }

private:
    int value_;
    int step_ = 1;
    static inline int live_instances_ = 0;
};

// ---- calling JavaScript from C++ -------------------------------------------

int sum_with(const emscripten::val& callback, int count)
{
    int total = 0;
    for (int index = 1; index <= count; ++index) {
        total += callback(index).as<int>();
    }
    return total;
}

double js_sqrt(double value)
{
    return emscripten::val::global("Math").call<double>("sqrt", value);
}

emscripten::val make_report(const std::string& name, int score)
{
    emscripten::val report = emscripten::val::object();
    report.set("name", name);
    report.set("score", score);
    report.set("passed", score >= 50);
    return report;
}

std::string emscripten_version()
{
    return std::to_string(__EMSCRIPTEN_major__) + '.' + std::to_string(__EMSCRIPTEN_minor__) + '.' + std::to_string(__EMSCRIPTEN_tiny__);
}

} // namespace

EMSCRIPTEN_BINDINGS(sample_02_embind)
{
    using namespace emscripten;

    function("add", &add);
    function("greet", &greet);
    function("byte_length", &byte_length);
    function("mean", &mean);
    function("primes_up_to", &primes_up_to);
    function("translate", &translate);
    function("color_name", &color_name);
    function("next_color", &next_color);
    function("sum_with", &sum_with);
    function("js_sqrt", &js_sqrt);
    function("make_report", &make_report);
    function("emscripten_version", &emscripten_version);

    register_vector<int>("VectorInt");

    value_object<Point>("Point").field("x", &Point::x).field("y", &Point::y);

    enum_<Color>("Color")
        .value("Red", Color::Red)
        .value("Green", Color::Green)
        .value("Blue", Color::Blue);

    class_<Counter>("Counter")
        .constructor<int>()
        .function("increment", &Counter::increment)
        .function("value", &Counter::value)
        .property("step", &Counter::step, &Counter::set_step)
        .class_function("live_instances", &Counter::live_instances);
}
