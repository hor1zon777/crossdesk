#include "crossdesk_ui.h"
#include "slint_render_test_platform.h"
#include "ui/model_update.h"
#include "ui/ui_localization.h"

#include <algorithm>
#include <iostream>
#include <fstream>
#include <cstdlib>
#include <string>

using namespace std::chrono_literals;

namespace {
bool Check(bool value, const char* message) {
  if (!value) std::cerr << message << '\n';
  return value;
}

auto CreateMainWindow() {
  auto main = crossdesk::ui::MainWindow::create();
  // Text and language options now come from the application. Load them before
  // measuring or clicking layouts whose geometry depends on their labels.
  crossdesk::ui_localization::ApplyMainWindowStrings(main, 0);
  main->set_language_index(0);
  return main;
}

bool VerifyStreamPopups(RenderTestPlatform& platform) {
  auto stream = crossdesk::ui::StreamWindow::create();
  auto& screen = *platform.adapter;
  stream->window().set_size(slint::LogicalSize({1280, 720}));
  stream->set_video_settings_enabled(true);
  // Exercise the Windows toolbar, including shortcuts and privacy controls.
  stream->set_secure_attention_supported(true);
  stream->set_privacy_visible(true);
  stream->show();
  const int top = int(stream->get_video_area_top());
  auto displays = std::make_shared<slint::VectorModel<slint::SharedString>>();
  auto transfers = std::make_shared<slint::VectorModel<crossdesk::ui::FileTransferEntry>>();
  stream->set_displays(displays);
  stream->set_file_transfers(transfers);
  bool file_visible = false;
  unsigned ticks = 0;
  slint::Timer sync;
  sync.start(slint::TimerMode::Repeated, 16ms, [&] {
    // Match the live session's model synchronization, including long clicks.
    crossdesk::ui::UpdateModelRows(*displays,
        std::vector<slint::SharedString>{"Display 1", "Display 2", "Display 3"});
    crossdesk::ui::FileTransferEntry entry{};
    entry.name = "test.txt"; entry.progress = (++ticks % 100) / 100.f;
    crossdesk::ui::UpdateModelRows(*transfers, std::vector(8, entry));
    stream->set_file_transfer_visible(file_visible);
  });
  int remote_presses = 0, remote_releases = 0, remote_scrolls = 0;
  stream->on_pointer_input([&](auto, auto kind, float, float) {
    if (kind == slint::PointerEventKind::Down) ++remote_presses;
    if (kind == slint::PointerEventKind::Up) ++remote_releases;
  });
  stream->on_scroll_input([&](float, float, float, float) { ++remote_scrolls; });
  int selected_display = -1;
  stream->on_switch_display([&](int index) { selected_display = index; });
  std::string shortcut;
  stream->on_send_shortcut([&](slint::SharedString text) { shortcut = text; });
  int video_changes = 0;
  stream->on_change_video_settings([&](int quality, int rate, int policy) {
    stream->set_video_quality_index(quality);
    stream->set_frame_rate_index(rate);
    stream->set_adaptation_policy_index(policy);
    ++video_changes;
  });
  stream->on_select_file([&] { file_visible = true; });
  bool close_synchronously = false;
  stream->on_close_file_transfer([&] {
    // The real application hides this on its next synchronization tick.
    file_visible = false;
    if (close_synchronously) stream->set_file_transfer_visible(false);
  });
  screen.Settle();
  const auto video_cleared = [&](int x, int y) {
    const auto p = screen.pixels.at(y * screen.extent.width + x);
    return p.r == 17 && p.g == 17 && p.b == 17;
  };
  // UU 44x44 floating ball (docked left at x=8..52, y=12..56 -> center (30, top+34))
  // opens the frosted categorized Control Center menu (x=60..324, y=12..).
  for (int repeat = 0; repeat < 2; ++repeat) {
    // Open Control Center menu from floating ball.
    screen.Click(30, float(top + 34));
    if (!Check(screen.Light(305, top + 20), "Control Center menu must open without pointer movement")) return false;
    // Display chip row (3 displays): chip 1 ("Display 2") center at x=191, y=top+54.
    screen.Click(191, float(top + 54), 4);
    if (!Check(selected_display == 1, "Display selection must survive live refresh")) return false;
    // Windows System Shortcuts inside Control Center: "Win+L" button at x=250, y=top+190.
    screen.Click(250, float(top + 190), 4);
    if (!Check(shortcut == "Win+L" && video_cleared(180, top + 120),
               "Shortcut selection must close the Control Center menu immediately")) return false;
    // Re-open Control Center and expand Video Settings drawer (Settings row at y=top+88).
    screen.Click(30, float(top + 34));
    screen.Click(180, float(top + 88), 4);
    if (!Check(stream->get_video_menu_open() && screen.Light(338, top + 130),
               "Video settings drawer must expand without pointer movement")) return false;
    // Video quality row 1 ("Low") inside expanded drawer at x=120, y=top+154.
    screen.Click(120, float(top + 154), 4);
    screen.Click(900, float(top + 300));
    if (!Check(!stream->get_video_menu_open() && video_changes == repeat + 1,
               "Video selection and outside dismissal must respond immediately")) return false;
  }
  if (!Check(remote_presses == 0 && remote_releases == 0 && remote_scrolls == 0,
             "Menu gestures must not be forwarded to the peer")) return false;
  // Open File Transfer progress card via Control Center -> Select File row (y=top+270).
  screen.Click(30, float(top + 34));
  screen.Click(180, float(top + 270));
  const int panel_y = top + int(stream->get_video_area_height()) - 220;
  if (!Check(file_visible && screen.Light(22, panel_y + 18),
             "File progress must appear without pointer movement")) return false;
  // Header/padding is outside the list's own input handler.
  screen.Click(22, float(panel_y + 18), 4);
  stream->window().dispatch_pointer_scroll_event(
      slint::LogicalPosition({22, float(panel_y + 18)}), 0, -60);
  screen.Settle();
  if (!Check(remote_presses == 0 && remote_releases == 0 && remote_scrolls == 0,
             "File progress header and padding must consume input locally")) return false;
  const slint::LogicalPosition panel_point({22, float(panel_y + 18)});
  const slint::LogicalPosition outside({900, float(top + 300)});
  stream->window().dispatch_pointer_press_event(panel_point, slint::PointerEventButton::Left);
  screen.Settle(4);
  stream->window().dispatch_pointer_move_event(outside);
  stream->window().dispatch_pointer_release_event(outside, slint::PointerEventButton::Left);
  screen.Settle();
  if (!Check(remote_presses == 0 && remote_releases == 0,
             "Dragging out of the file panel must not release a button on the peer")) return false;
  // Close button inside 380px wide bottom-left card (x = 16 + 12 + 360 - 12 = 376, y = panel_y + 18).
  screen.Click(376, float(panel_y + 18), 4);
  if (!Check(!file_visible && video_cleared(22, panel_y + 18),
             "File progress close must clear its pixels without pointer movement")) return false;
  if (!Check(remote_presses == 0 && remote_releases == 0,
             "Closing file progress must not send an orphan pointer release")) return false;
  close_synchronously = true;
  screen.Click(30, float(top + 34));
  screen.Click(180, float(top + 270));
  screen.Click(376, float(panel_y + 18), 4);
  if (!Check(!file_visible && video_cleared(22, panel_y + 18) && remote_releases == 0,
             "Synchronous file panel dismissal must consume its closing release")) return false;
  screen.Click(900, float(top + 300));
  return Check(remote_presses == 1 && remote_releases == 1,
               "Closing local menus must restore remote input");
}

bool VerifyWorkbenchPopups(RenderTestPlatform& platform) {
  auto main = CreateMainWindow();
  auto& screen = *platform.adapter;
  const float width = main->get_minimum_window_width();
  const float height = main->get_minimum_window_height();
  main->window().set_size(slint::LogicalSize({width, height}));
  main->show();
  auto groups = std::make_shared<slint::VectorModel<slint::SharedString>>(
      std::vector<slint::SharedString>{"All", "Ungrouped", "Lab"});
  main->set_recent_groups(groups);
  int selected_group = -1;
  main->on_recent_group_selected([&](int index) { selected_group = index; });
  screen.Settle();
  // UU Remote Assist page (920x632, 40px inline utility bar + 240px sidebar + 680px workspace):
  // Recent Connections GroupFilter (152x30) sits flush right in 600px column at x=728..880, y=390..422.
  const int filter_x = int(width) - 116;
  const int filter_y = 406;
  const auto filter_closed = screen.Region(filter_x - 70, filter_y + 24, 140, 80);
  screen.Click(float(filter_x), float(filter_y));
  if (!Check(screen.Region(filter_x - 70, filter_y + 24, 140, 80) != filter_closed,
             "Group filter must reveal its contents while the pointer stays on the trigger")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(screen.Region(filter_x - 70, filter_y + 24, 140, 80) == filter_closed,
             "Escape must dismiss the group filter")) return false;
  screen.Click(float(filter_x), float(filter_y));
  // 3 items: row 0 (28px), row 1 (28px), divider (6px), row 2 ("Lab", 28px) -> y ≈ filter_y + 100.
  screen.Click(float(filter_x), float(filter_y + 100), 4);
  if (!Check(selected_group == 2 && main->get_recent_group_index() == 2,
             "Group selection must survive a held click")) return false;
  // More menu button in 40px inline utility bar: x=width-28, y=20. Dropdown opens at y=44.
  screen.Click(width - 28.0f, 20.0f);
  screen.Click(width - 80.0f, 65.0f, 4);
  if (!Check(main->get_settings_open(), "Application menu must open settings on click")) return false;
  // Inline SettingsView (x=240..920, y=40..632): UuSegmentTabs at y=100..136 (center 118).
  // Visual tab 3 ("视频 · 桌面墙" -> logical 1) at x=516..605 (center 560); tab 0 ("常规" -> logical 0) at x=280..316 (center 298).
  screen.Click(560.0f, 118.0f, 4);
  if (!Check(main->get_settings_tab() == 1, "Settings tabs must switch without pointer movement")) return false;
  screen.Click(298.0f, 118.0f, 4);
  if (!Check(main->get_settings_tab() == 0, "Settings tabs must switch back immediately")) return false;
  // Language SettingsSelect (width 184) right-aligned in the first 72px card (no section
  // header above it) at x=680..864, y=186.
  const int combo_x = 772;
  const int combo_y = 186;
  const int popup_y = 204;
  const auto combo_closed = screen.Region(combo_x - 35, popup_y + 2, 60, 60);
  screen.Click(float(combo_x), float(combo_y));
  if (!Check(screen.Region(combo_x - 35, popup_y + 2, 60, 60) != combo_closed,
             "Settings dropdown must animate open without pointer movement")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(screen.Region(combo_x - 35, popup_y + 2, 60, 60) == combo_closed,
             "Escape must dismiss the settings dropdown")) return false;
  screen.Click(float(combo_x), float(combo_y));
  screen.Click(float(combo_x), float(popup_y + 42), 4);
  if (!Check(main->get_language_index() == 1, "Settings dropdown must apply a selected row")) return false;
  // Switch to Tab 1 ("视频 · 桌面墙") where Codec dropdown lives (x=744..864, y=186).
  // A session starting while a codec menu is open disables the setting.
  screen.Click(560.0f, 118.0f, 4);
  const int codec_x = 804;
  const int codec_y = 186;
  screen.Click(float(codec_x), float(codec_y));
  main->set_settings_session_active(true);
  screen.Settle();
  screen.Click(float(codec_x), float(codec_y + 52), 4);
  if (!Check(main->get_codec_index() == 0,
             "A disabled codec dropdown must close and reject its stale options")) return false;
  main->set_settings_session_active(false);
  // Inline Settings footer Cancel button (68x32 at x=734..802, y=584..616).
  screen.Click(768.0f, 600.0f);
  if (!Check(!main->get_settings_open(), "Settings Cancel must close the dialog immediately")) return false;
  // More menu -> Messages (row 2 at y=99) & About (row 5 at y=208).
  screen.Click(width - 28.0f, 20.0f);
  screen.Click(width - 80.0f, 99.0f, 4);
  if (!Check(main->get_messages_open(), "Messages must open directly from the application menu")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(!main->get_messages_open(), "Escape must dismiss Messages")) return false;
  screen.Click(width - 28.0f, 20.0f);
  screen.Click(width - 80.0f, 208.0f, 4);
  if (!Check(main->get_about_open(), "About must open directly from the application menu")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  return Check(!main->get_about_open(), "Escape must dismiss About");
}

bool VerifyAutostartSettings(RenderTestPlatform& platform) {
  auto main = CreateMainWindow();
  auto& screen = *platform.adapter;
  using Status = crossdesk::ui::AutostartStatus;
  const float width = main->get_minimum_window_width();
  const float height = main->get_minimum_window_height();
  main->window().set_size(slint::LogicalSize({width, height}));
  main->set_autostart_system_managed(true);
  main->set_autostart_enabled(true); // Stale app preference must not label system state.
  main->set_autostart_status(Status::Disabled);
  int refreshes = 0;
  main->on_refresh_autostart_status([&] { ++refreshes; });
  main->show(); main->set_settings_open(true); screen.Settle();
  if (!Check(refreshes == 1, "Opening managed autostart settings must query the system")) return false;
  // Autostart card is the second 72px card on Tab 0 (x=280..880, y=226..298); ToggleSwitch center at (845, 262).
  const float toggle_x = 845.0f, toggle_y = 262.0f;
  const auto toggle_pixels = [&] {
    return screen.Region(int(toggle_x - 18), int(toggle_y - 10), 36, 20);
  };
  const auto save_snapshot = [&](const std::string& suffix) {
    if (const char* snapshot = std::getenv("CROSSDESK_AUTOSTART_UI_SNAPSHOT")) {
      std::ofstream out(std::string(snapshot) + suffix, std::ios::binary);
      out << "P6\n" << screen.extent.width << ' ' << screen.extent.height << "\n255\n";
      for (const auto pixel : screen.pixels) { out.put(pixel.r); out.put(pixel.g); out.put(pixel.b); }
    }
  };
  const auto disabled = toggle_pixels();
  save_snapshot(".settings.ppm");
  main->set_autostart_status(Status::Enabled); screen.Settle();
  const auto enabled = toggle_pixels();
  if (!Check(enabled != disabled,
             "The autostart switch must reflect system changes while settings stay open")) return false;
  main->set_autostart_status(Status::Disabled); screen.Settle();
  screen.Click(toggle_x, toggle_y);
  if (!Check(main->get_autostart_guide_open() && main->get_autostart_status() == Status::Disabled &&
                 main->get_autostart_enabled(),
             "Clicking the disabled system switch opens guidance without changing state or preference")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(toggle_pixels() == disabled, "The system switch must not flip when guidance closes")) return false;
  screen.Click(toggle_x, toggle_y);
  // Autostart guidance modal (460x380 centered in 920x632 -> x=230..690, y=126..506):
  // Footer y=442..506 (center 474); Refresh SecondaryButton on left (x=294), OK PrimaryButton on right (x=598..666).
  // Sample the left #3A7BFC padding (x=604) to avoid hitting centered white button text.
  const auto button_y = [&]() {
    const int x = 604, y = 474;
    const auto p = screen.pixels.at(y * screen.extent.width + x);
    return p.b > 200 && p.r < 90 && p.g > 90 && p.g < 160 ? y : -1;
  };
  int refresh_y = button_y();
  if (!Check(refresh_y > 0, "Autostart guide buttons must fit inside the minimum window")) return false;
  save_snapshot("");
  screen.Click(294.0f, float(refresh_y));
  if (!Check(refreshes == 2, "Autostart guide Refresh must query the actual system")) return false;
  main->set_autostart_status(Status::Checking); screen.Settle();
  screen.Click(294.0f, float(button_y()));
  if (!Check(refreshes == 2, "Refresh is disabled while the system query is pending")) return false;
  for (const auto status : {Status::Failed, Status::Unsupported, Status::Enabled}) {
    main->set_autostart_status(status); screen.Settle();
    if (!Check(button_y() > 0, "Error and unsupported states must remain readable and dismissible")) return false;
  }
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(!main->get_autostart_guide_open() && main->get_settings_open(),
             "Escape closes the guide without cancelling other settings")) return false;
  if (!Check(toggle_pixels() == enabled, "The switch must still follow system state after opening guidance")) return false;
  screen.Click(toggle_x, toggle_y);
  if (!Check(main->get_autostart_guide_open() && main->get_autostart_status() == Status::Enabled,
             "Clicking the enabled system switch must also open guidance without changing state")) return false;
  screen.Click(632.0f, float(button_y()));
  if (!Check(!main->get_autostart_guide_open(), "The guide confirmation must close immediately")) return false;
  if (!Check(toggle_pixels() == enabled, "Dismissing guidance must keep the system switch enabled")) return false;
  main->set_autostart_guide_open(true); main->set_settings_open(false); screen.Settle();
  if (!Check(!main->get_autostart_guide_open(), "Closing settings must also dismiss its guide")) return false;
  main->set_autostart_system_managed(false);
  main->set_settings_open(true); screen.Settle();
  screen.Click(toggle_x, toggle_y);
  return Check(refreshes == 2 && !main->get_autostart_enabled() && !main->get_autostart_guide_open(),
               "Other platforms toggle their autostart preference directly without querying Harmony or opening guidance");
}

bool VerifyGalleryPopups(RenderTestPlatform& platform) {
  auto wall = CreateMainWindow();
  auto& screen = *platform.adapter;
  wall->set_gallery_mode(true);
  wall->window().set_size(slint::LogicalSize({900, 600}));
  wall->set_gallery_count(8);
  wall->set_gallery_connected(8);
  wall->set_gallery_groups(std::make_shared<slint::VectorModel<slint::SharedString>>(
      std::vector<slint::SharedString>{"All", "Lab"}));
  auto network = std::make_shared<slint::VectorModel<crossdesk::ui::GalleryNetworkDevice>>();
  wall->set_gallery_network_devices(network);
  wall->show();
  unsigned ticks = 0;
  slint::Timer sync;
  sync.start(slint::TimerMode::Repeated, 16ms, [&] {
    crossdesk::ui::GalleryNetworkDevice row{};
    row.id = "123456789"; row.name = "Test device";
    row.inbound = slint::SharedString(std::to_string(++ticks) + " kbps");
    crossdesk::ui::UpdateModelRows(*network, std::vector(8, row));
  });
  screen.Settle();
  const auto baseline = screen.Region(75, 100, 740, 400);
  for (int repeat = 0; repeat < 2; ++repeat) {
    screen.Click(162, 578);
    if (!Check(wall->get_gallery_network_open() && screen.Region(75, 100, 740, 400) != baseline,
               "DeskHub network dialog must paint immediately during live refresh")) return false;
    // Fluent 44x32 close button sits at top-right of 760x568 centered dialog (x=786..830, y=16..48).
    if (repeat == 0) screen.Click(808, 32, 4);
    else screen.Key(slint::platform::key_codes::Escape);
    if (!Check(!wall->get_gallery_network_open() && screen.Region(75, 100, 740, 400) == baseline,
               "DeskHub network dialog must close completely without pointer movement")) return false;
  }
  // Open the add menu in the 48px top bar (x=642..706, center 674, 24), then select its first row.
  const auto menu_closed = screen.Region(480, 44, 220, 60);
  screen.Click(674, 24);
  if (!Check(screen.Region(480, 44, 220, 60) != menu_closed,
             "DeskHub add menu must appear without pointer movement")) return false;
  screen.Click(590, 62, 4);
  if (!Check(wall->get_gallery_adding(), "Add menu must open the device dialog")) return false;
  // Two-zone UuFluentModal (448px wide centered in 900x600): Cancel button at x=504..572 (center 538), y=417.
  screen.Click(538, 417, 4);
  return Check(!wall->get_gallery_adding(), "Add dialog Cancel must respond immediately");
}

bool VerifyUpdateRecovery(RenderTestPlatform& platform) {
  auto main = CreateMainWindow();
  auto& screen = *platform.adapter;
  const float width = main->get_minimum_window_width();
  const float height = main->get_minimum_window_height();
  main->window().set_size(slint::LogicalSize({width, height}));
  main->set_update_available(true);
  main->set_update_install_available(true);
  main->set_latest_version("v2.0.0");
  int install_requests = 0, manual_downloads = 0;
  main->on_open_download([&] { ++install_requests; main->set_update_confirm_open(true); });
  main->on_open_manual_download([&] { ++manual_downloads; });
  main->show();
  screen.Settle();
  // Two-zone 480x504 Update Available modal centered in 920x632 (x=220..700, y=64..568):
  // Footer y=504..568 (center 536); PrimaryButton (68px) at x=608..676 (center 642), Manual Download (68px) at x=530..598 (center 564).
  const float button_y = 536.0f;
  const float action_x = 642.0f;
  const float manual_x = 564.0f;
  const auto action_pixels = [&] {
    return screen.Region(int(action_x - 30), int(button_y - 12), 60, 24);
  };
  const auto install_label = action_pixels();
  main->set_update_install_failed(true);
  main->set_update_install_status(crossdesk::ui_localization::Text(
      crossdesk::localization::update_install_failed[0] + "\nDownload failed"));
  screen.Settle();
  if (!Check(action_pixels() != install_label,
             "A failed update must visibly replace Install update with Retry update")) return false;
  screen.Click(manual_x, button_y);
  if (!Check(manual_downloads == 1 && install_requests == 0 && !main->get_update_confirm_open(),
             "Manual download must remain reachable after failure without starting automatic installation")) return false;
  screen.Click(action_x, button_y);
  if (!Check(install_requests == 1 && main->get_update_confirm_open(),
             "Retry must open the installation confirmation")) return false;
  screen.Key(slint::platform::key_codes::Escape);
  if (!Check(!main->get_update_confirm_open(), "Retry confirmation must remain cancellable")) return false;
  main->set_update_install_busy(true);
  screen.Settle();
  screen.Click(action_x, button_y);
  screen.Click(manual_x, button_y);
  if (!Check(install_requests == 1 && manual_downloads == 1,
             "Recovery buttons must reject repeated clicks while an update is running")) return false;
  main->set_update_install_busy(false);
  main->set_update_install_available(false);
  main->set_update_install_status(crossdesk::ui_localization::Text(
      crossdesk::localization::update_install_failed_manual[0]));
  // The application's primary action falls back to manual download when the
  // current installation or signed manifest no longer supports automatic updates.
  main->on_open_download([&] { ++manual_downloads; });
  screen.Settle();
  screen.Click(action_x, button_y);
  return Check(manual_downloads == 2 && !main->get_update_confirm_open(),
               "An unavailable automatic retry must retain the primary manual download action");
}

bool VerifyServerPanel(RenderTestPlatform& platform) {
  auto panel = crossdesk::ui::ServerWindow::create();
  auto& screen = *platform.adapter;
  panel->set_controllers(std::make_shared<slint::VectorModel<crossdesk::ui::ControllerEntry>>(
      std::vector<crossdesk::ui::ControllerEntry>{{"1", "First"}, {"2", "Second"}}));
  panel->window().set_size(slint::LogicalSize({225, panel->get_content_height()}));
  panel->show();
  int selected = -1, disconnected = 0, picked = 0;
  panel->on_controller_selected([&](int index) { selected = index; });
  panel->on_disconnect_all([&] { ++disconnected; });
  panel->on_select_file([&] { ++picked; panel->set_file_transfer_visible(true); });
  slint::Timer sync;
  sync.start(slint::TimerMode::Repeated, 16ms, [&] {
    const auto height = unsigned(panel->get_content_height());
    if (screen.extent.height != height)
      panel->window().set_size(slint::LogicalSize({225, float(height)}));
    panel->set_file_progress(0.5);
  });
  screen.Settle();
  screen.Click(50, 84, 4);
  if (!Check(selected == 1, "Controlled-side controller selection must respond to a held click")) return false;
  const auto normal_height = screen.extent.height;
  screen.Click(180, 123, 4);
  if (!Check(panel->get_confirming_disconnect() && screen.extent.height == normal_height,
             "Disconnect confirmation must use the space reserved below the buttons")) return false;
  screen.Click(110, 123, 4);
  if (!Check(!panel->get_confirming_disconnect() && disconnected == 0 && screen.extent.height == normal_height,
             "Cancel must clear the confirmation and preserve the panel height")) return false;
  screen.Click(180, 123, 4);
  screen.Click(180, 123, 4);
  if (!Check(disconnected == 1 && !panel->get_confirming_disconnect(),
             "Disconnect all must require and accept confirmation")) return false;
  screen.Click(110, 123, 4);
  return Check(picked == 1 && screen.extent.height == normal_height + 58,
               "Controlled-side file progress must resize the panel immediately");
}
}  // namespace

int main() {
  auto platform = std::make_unique<RenderTestPlatform>();
  auto* backend = platform.get();
  slint::platform::set_platform(std::move(platform));
  if (!VerifyStreamPopups(*backend)) return 1;
  if (!VerifyWorkbenchPopups(*backend)) return 2;
  if (!VerifyGalleryPopups(*backend)) return 3;
  if (!VerifyServerPanel(*backend)) return 4;
  if (!VerifyAutostartSettings(*backend)) return 5;
  if (!VerifyUpdateRecovery(*backend)) return 6;
  std::cout << "Slint popup rendering and local input passed.\n";
}
