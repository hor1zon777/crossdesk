#include "crossdesk_ui.h"
#include "ui/model_update.h"

#include <slint-platform.h>

#include <chrono>
#include <iostream>
#include <memory>
#include <string>
#include <thread>
#include <vector>

namespace {
// Match the retained software buffer used by the Harmony desktop adapter.
// A full window snapshot would conceal missing damage/redraw notifications.
class TestWindow : public slint::platform::WindowAdapter {
 public:
  slint::platform::SoftwareRenderer software{
      slint::platform::SoftwareRenderer::RepaintBufferType::ReusedBuffer};
  std::vector<slint::Rgb8Pixel> pixels = std::vector<slint::Rgb8Pixel>(1280 * 720);
  bool dirty = true;
  slint::PhysicalSize size() override { return slint::PhysicalSize({1280, 720}); }
  slint::platform::AbstractRenderer& renderer() override { return software; }
  void request_redraw() override { dirty = true; }
  void Render() {
    if (!dirty && !window().has_active_animations()) return;
    dirty = false;
    software.render(pixels, 1280);
  }
};

class TestPlatform : public slint::platform::Platform {
 public:
  TestWindow* adapter = nullptr;
  std::unique_ptr<slint::platform::WindowAdapter> create_window_adapter() override {
    auto result = std::make_unique<TestWindow>();
    adapter = result.get();
    return result;
  }
};
}  // namespace

int main() {
  auto platform = std::make_unique<TestPlatform>();
  auto* backend = platform.get();
  slint::platform::set_platform(std::move(platform));
  auto stream = crossdesk::ui::StreamWindow::create();
  auto& adapter = *backend->adapter;
  stream->window().dispatch_resize_event(slint::LogicalSize({1280, 720}));
  stream->show();
  stream->set_secure_attention_supported(false);
  stream->set_privacy_visible(true);
  auto rows = std::make_shared<slint::VectorModel<crossdesk::ui::NetworkStatsRow>>();
  stream->set_stats_rows(rows);
  std::vector<crossdesk::ui::NetworkStatsRow> stats(4);
  unsigned samples = 0;
  bool stats_visible = false;
  stream->on_toggle_stats([&] { stats_visible = !stats_visible; });
  // Synchronize inside a Slint timer, exactly as GuiApplication does. Updating
  // before update_timers_and_animations would use the previous animation tick.
  slint::Timer sync;
  sync.start(slint::TimerMode::Repeated, std::chrono::milliseconds(16), [&] {
    stream->set_stats_visible(stats_visible);
    // Keep values changing while the panel animates, as during a live session.
    stats[0].inbound = slint::SharedString(std::to_string(++samples) + " kbps");
    crossdesk::ui::UpdateModelRows(*rows, stats);
  });
  const auto tick = [&] {
    slint::platform::update_timers_and_animations();
    adapter.Render();
  };
  const auto settle = [&](int frames = 12) {
    for (int i = 0; i < frames; ++i) {
      std::this_thread::sleep_for(std::chrono::milliseconds(16));
      tick();
    }
  };
  settle();
  const float top = stream->get_video_area_top();
  const auto click_point = [&](float x, float y) {
    const slint::LogicalPosition pt({x, y});
    stream->window().dispatch_pointer_move_event(pt);
    stream->window().dispatch_pointer_press_event(pt, slint::PointerEventButton::Left);
    stream->window().dispatch_pointer_release_event(pt, slint::PointerEventButton::Left);
    settle(20);
  };
  for (bool dock_right : {false, true}) {
    if (dock_right) {
      // Drag the 44x44 floating ball from the left edge to the right edge.
      stream->invoke_begin_control_drag(30, 34);
      stream->invoke_move_control_drag(1250, 34);
      stream->invoke_end_control_drag();
      settle();
    }
    // Open the frosted Control Center menu by clicking the docked 44x44 floating ball.
    const float ball_x = dock_right ? 1250.0f : 30.0f;
    click_point(ball_x, top + 34.0f);
    // Inside Control Center (menu-x = 60 left-docked, 956 right-docked; y = 12):
    // Settings (34) + sep (1) + Mouse (34) + sep (1) + Audio (34) + File (34) -> Stats row center y = 12 + 189 = 201.
    const int menu_x = dock_right ? 956 : 60;
    const slint::LogicalPosition button({float(menu_x + 120), top + 201.0f});
    // Detached StatisticsPanel HUD (width 352, y = 12..246): x = 916 when left-docked, 594 when right-docked menu open.
    const int stats_x = dock_right ? 594 : 916;
    stream->window().dispatch_pointer_move_event(button);
    settle(15);
    for (bool expanded : {true, false, true, false}) {
      stream->window().dispatch_pointer_press_event(button, slint::PointerEventButton::Left);
      stream->window().dispatch_pointer_release_event(button, slint::PointerEventButton::Left);
      settle(); // No pointer movement: animation must finish on its own.
      if (stats_visible != expanded) {
        std::cerr << "Network status button did not toggle the panel; dock_right="
                  << dock_right << '\n';
        return 1;
      }
      for (int y : {30, 180}) {
        const auto pixel = adapter.pixels[(int(top) + y) * 1280 + stats_x + 12];
        const bool painted = pixel.r >= 220 && pixel.g >= 220 && pixel.b >= 220;
        const bool cleared = pixel.r == 17 && pixel.g == 17 && pixel.b == 17;
        if (expanded ? !painted : !cleared) {
          std::cerr << "Stats must fully " << (expanded ? "expand" : "collapse")
                    << " without pointer movement; dock_right=" << dock_right
                    << ", y=" << y << ", pixel=" << int(pixel.r) << ','
                    << int(pixel.g) << ',' << int(pixel.b) << '\n';
          return 1;
        }
        if (stream->invoke_is_local_control_area(float(stats_x + 12), float(y)) != expanded) {
          std::cerr << "Stats input area must match the rendered panel\n";
          return 1;
        }
      }
    }
  }
  std::cout << "Stream stats retained-buffer rendering passed.\n";
}
