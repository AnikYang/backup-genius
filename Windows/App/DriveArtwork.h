#pragma once

#include <winrt/Microsoft.UI.Xaml.Automation.h>
#include <winrt/Microsoft.UI.Input.h>
#include <winrt/Microsoft.UI.Xaml.Controls.h>
#include <winrt/Microsoft.UI.Xaml.Input.h>
#include <winrt/Microsoft.UI.Xaml.Shapes.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <memory>
#include <vector>

namespace artwork {
using namespace winrt;
using namespace winrt::Microsoft::UI::Xaml;
using namespace winrt::Microsoft::UI::Xaml::Controls;
using winrt::Windows::Foundation::Point;

struct Vertex { double x, y, z; };
struct Face {
    std::array<Vertex, 4> vertices;
    Windows::UI::Color color;
};

class Drive {
public:
    Drive() {
        box(0.82, 0.97, 0.19, 0, 0.06, 0, {255, 255, 176, 12});
        box(0.826, 0.106, 0.198, 0, -0.91, 0, {255, 191, 197, 200});
        box(0.071, 0.06, 0.012, 0, 0.51, 0.197, {255, 189, 98, 3});
        box(0.13, 0.19, 0.016, 0, 0.24, 0.197, {255, 191, 98, 3});
        box(0.034, 0.18, 0.012, 0, -0.10, 0.197, {255, 191, 98, 3});
        box(0.035, 0.031, 0.013, 0.62, -0.915, 0.202, {255, 255, 255, 253});
        box(0.18, 0.014, 0.049, 0, -1.019, 0, {255, 45, 50, 57});
        for (auto side : {-0.59, 0.59})
            box(0.066, 0.35, 0.019, side, -0.03, -0.203, {255, 188, 96, 7});
    }

    void reset() { yaw = -0.13; pitch = 0.065; redraw(); }

    Canvas canvas;
    Point last{};
    bool dragging{};
    double yaw{}, pitch{};

    void redraw() {
        const auto cx = std::cos(pitch), sx = std::sin(pitch);
        const auto cy = std::cos(yaw), sy = std::sin(yaw);
        auto transform = [&](Vertex p) {
            const auto y = p.y * cx - p.z * sx, z = p.y * sx + p.z * cx;
            return Vertex{p.x * cy + z * sy, y, z * cy - p.x * sy};
        };
        struct Visible {
            std::array<Point, 4> points;
            Windows::UI::Color fill;
            double depth{};
        };
        std::vector<Visible> visible;
        for (const auto& face : faces_) {
            Visible shape{};
            const auto a = transform(face.vertices[0]), b = transform(face.vertices[1]), c = transform(face.vertices[2]);
            const auto normal = Vertex{(b.y-a.y)*(c.z-a.z)-(b.z-a.z)*(c.y-a.y),
                                       (b.z-a.z)*(c.x-a.x)-(b.x-a.x)*(c.z-a.z),
                                       (b.x-a.x)*(c.y-a.y)-(b.y-a.y)*(c.x-a.x)};
            if (normal.z <= 0.00001) continue;
            for (size_t i = 0; i < shape.points.size(); ++i) {
                const auto p = transform(face.vertices[i]);
                shape.points[i] = {float(90 + p.x * 54), float(74 - p.y * 54)};
                shape.depth += p.z;
            }
            const auto length = std::sqrt(normal.x*normal.x + normal.y*normal.y + normal.z*normal.z);
            const auto light = 0.70 + 0.34 * std::clamp((-0.32*normal.x + 0.48*normal.y + 0.81*normal.z) / length, 0.0, 1.0);
            const auto channel = [&](uint8_t v) { return static_cast<uint8_t>(std::min(v * light, 255.0)); };
            shape.fill = {255, channel(face.color.R), channel(face.color.G), channel(face.color.B)};
            visible.push_back(shape);
        }
        std::stable_sort(visible.begin(), visible.end(), [](const auto& a, const auto& b) { return a.depth < b.depth; });
        canvas.Children().Clear();
        for (const auto& face : visible) {
            Shapes::Polygon polygon;
            for (const auto& p : face.points) polygon.Points().Append(p);
            polygon.Fill(Media::SolidColorBrush(face.fill));
            polygon.IsHitTestVisible(false);
            canvas.Children().Append(polygon);
        }
    }

private:
    void box(double w, double h, double d, double x, double y, double z, Windows::UI::Color color) {
        const std::array<Vertex, 8> v{{{x-w,y-h,z-d},{x+w,y-h,z-d},{x+w,y+h,z-d},{x-w,y+h,z-d},
                                      {x-w,y-h,z+d},{x+w,y-h,z+d},{x+w,y+h,z+d},{x-w,y+h,z+d}}};
        constexpr int edges[][4]{{4,5,6,7},{1,0,3,2},{0,4,7,3},{5,1,2,6},{7,6,2,3},{0,1,5,4}};
        for (const auto& e : edges) faces_.push_back({{v[e[0]],v[e[1]],v[e[2]],v[e[3]]}, color});
    }
    std::vector<Face> faces_;
};

inline UserControl interactiveDrive() {
    UserControl control;
    control.Width(180);
    control.Height(148);
    control.HorizontalAlignment(HorizontalAlignment::Center);
    control.IsTabStop(true);
    control.UseSystemFocusVisuals(false);
    Automation::AutomationProperties::SetName(control, L"可旋转的橙色硬盘");
    Automation::AutomationProperties::SetHelpText(control, L"使用方向键旋转，按回车键复位");
    auto drive = std::make_shared<Drive>();
    drive->canvas.Background(Media::SolidColorBrush(Windows::UI::Color{0, 0, 0, 0}));
    control.Content(drive->canvas);
    drive->reset();
    control.PointerPressed([drive](const Windows::Foundation::IInspectable& sender, const Input::PointerRoutedEventArgs& e) {
        const auto view = sender.as<UserControl>();
        drive->last = e.GetCurrentPoint(view).Position();
        drive->dragging = view.CapturePointer(e.Pointer());
        view.Focus(FocusState::Pointer);
    });
    control.PointerMoved([drive](const Windows::Foundation::IInspectable& sender, const Input::PointerRoutedEventArgs& e) {
        if (!drive->dragging) return;
        const auto point = e.GetCurrentPoint(sender.as<UserControl>()).Position();
        drive->yaw += (point.X - drive->last.X) * 0.018;
        drive->pitch += (point.Y - drive->last.Y) * 0.018;
        drive->last = point;
        drive->redraw();
    });
    control.PointerReleased([drive](const Windows::Foundation::IInspectable& sender, const Input::PointerRoutedEventArgs& e) {
        drive->dragging = false;
        sender.as<UserControl>().ReleasePointerCapture(e.Pointer());
    });
    control.PointerCaptureLost([drive](auto&&, auto&&) { drive->dragging = false; });
    control.DoubleTapped([drive](auto&&, auto&&) { drive->reset(); });
    control.KeyDown([drive](auto&&, const Input::KeyRoutedEventArgs& e) {
        using Key = Windows::System::VirtualKey;
        switch (e.Key()) {
        case Key::Left: drive->yaw -= 0.22; break;
        case Key::Right: drive->yaw += 0.22; break;
        case Key::Up: drive->pitch -= 0.22; break;
        case Key::Down: drive->pitch += 0.22; break;
        case Key::Enter: drive->reset(); break;
        default: return;
        }
        drive->redraw();
        e.Handled(true);
    });
    return control;
}
}
