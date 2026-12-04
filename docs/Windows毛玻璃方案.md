# Windows 组件毛玻璃方案（待实机实施）

> 状态：**方案稿，未实施**。macOS 侧已完成（`NSVisualEffectView` 深色烟熏）。
> 本文只描述 Windows 端要做什么、怎么验、哪里有坑，等有 Windows 机器时按第 9 节动手。

## 1. 目标与验收标准

组件模式（widget mode）下，Windows 面板要透出**模糊后**的桌面，与 macOS 观感对齐：

- 100% 透明度：壁纸的色块透过面板可见，但**细节不可辨**（读不出桌面文件名、看不清图标）；
- 文字保持可读（深色烟熏底 + 深色主题卡片，白字）；
- 非组件模式（完整应用窗口）必须**完全不透明**；
- 系统不支持 / 用户关掉透明效果时，**自动退回**当前的不透明面板，不出现黑屏或半透明黑块。

## 2. 现状

| 端 | 机制 | 代码位置 |
|---|---|---|
| macOS | `NSVisualEffectView`（`.hudWindow` + `darkAqua`），`alphaValue` 受滑块控制 | `mobile/macos/Runner/MainFlutterWindow.swift` |
| Windows | 无原生玻璃，Dart 侧画不透明背板兜底 | `DesktopWindowAdapter.supportsNativeGlass == false` |

Dart 侧已经把玻璃能力抽象成 `DesktopWindowAdapter.setWidgetGlass`，Windows 只要提供一个实现，页面层（深色卡片主题、透明根层、降级分支）**不用改**。

## 3. 技术选型

| 方案 | tint 可控 | 稳定性 | 结论 |
|---|---|---|---|
| `SetWindowCompositionAttribute` + `ACCENT_ENABLE_ACRYLICBLURBEHIND` | ✅ `GradientColor` 带 alpha | Win10 拖窗掉帧（微软 Win11 才修） | **主路径**：一处实现、两端一致、滑块有意义 |
| `DwmSetWindowAttribute` + `DWMWA_SYSTEMBACKDROP_TYPE` | ❌ 材质固定 | 官方 API、不掉帧 | **备选**：若 Win11 实测掉帧则切换，滑块退化为只管卡片 |
| `flutter_acrylic` 插件 | ✅ | 现成 | **不采用**：它要求接管 macOS 的 `contentViewController`，会和已修好的原生层级互斥 |

## 4. 参数映射

Windows 没有「磨砂强度」，只有 tint 颜色的 alpha。滑块语义按下面的公式换算：

```
widgetTintAlpha = 0.28 + 0.52 * widgetOpacity      // 0.28 .. 0.80
```

- 100% 透明（`widgetOpacity = 0`）→ tint 0.28，玻璃很薄、壁纸颜色明显；
- 0%（实心卡片）→ tint 0.80，几乎不透（此时卡片自己也盖住了）。

`GradientColor` 是 **ABGR**：`(alpha << 24) | (b << 16) | (g << 8) | r`，深色底取 `#1B1F27`。

## 5. 能力探测与降级矩阵

```cpp
// 版本
RTL_OSVERSIONINFOW osv{sizeof(osv)};
auto rtl = (decltype(&RtlGetVersion))GetProcAddress(
    GetModuleHandleW(L"ntdll.dll"), "RtlGetVersion");
if (rtl) rtl(&osv);
bool win10_1803 = osv.dwBuildNumber >= 17134;
bool win11      = osv.dwBuildNumber >= 22000;

// DWM 合成是否开启（远程桌面、部分虚拟机为 false）
BOOL composition = FALSE;
DwmIsCompositionEnabled(&composition);

// 用户是否关掉「透明效果」（设置 → 个性化 → 颜色）
BOOL animations = TRUE;
SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animations, 0);
```

| 情况 | 行为 |
|---|---|
| Win11 22H2+ | accent policy（或备选 backdrop） |
| Win10 1803–21H2 | accent policy，接受拖窗略掉帧 |
| Win10 < 1803 / Win7 | **不启用**，不透明面板 |
| DWM 合成关闭（远程桌面等） | **不启用** |
| 「透明效果」关闭 / 节能模式 | **不启用** |
| API 返回失败 | 立即 `ACCENT_DISABLED` + 恢复不透明，写日志 |

## 6. 原生实现（骨架）

新增 `mobile/windows/runner/window_glass.h` / `.cpp`：

```cpp
// window_glass.h
#pragma once
#include <windows.h>

namespace glass {
// 系统是否具备条件（版本 + 合成 + 透明效果开关）。
bool IsSupported();
// tint: 0..1，映射到 GradientColor 的 alpha；失败返回 false，调用方必须降级。
bool Apply(HWND hwnd, double tint, bool dark);
// 关闭特效并恢复不透明窗口。
void Restore(HWND hwnd);
}  // namespace glass
```

```cpp
// window_glass.cpp（主路径）
#include "window_glass.h"
#include <dwmapi.h>
#pragma comment(lib, "dwmapi.lib")

namespace {
enum AccentState {
  ACCENT_DISABLED = 0,
  ACCENT_ENABLE_ACRYLICBLURBEHIND = 4,
};
struct AccentPolicy {
  int AccentState;
  int AccentFlags;
  int GradientColor;  // ABGR
  int AnimationId;
};
struct WindowCompositionAttributeData {
  int Attribute;  // WCA_ACCENT_POLICY = 19
  PVOID Data;
  ULONG SizeOfData;
};
using SetWindowCompositionAttributeFn =
    BOOL(WINAPI*)(HWND, WindowCompositionAttributeData*);
}  // namespace

bool glass::Apply(HWND hwnd, double tint, bool dark) {
  static auto set_accent = reinterpret_cast<SetWindowCompositionAttributeFn>(
      GetProcAddress(GetModuleHandleW(L"user32.dll"),
                     "SetWindowCompositionAttribute"));
  if (!set_accent) return false;

  const int alpha = static_cast<int>(255 * (tint < 0.0 ? 0.0 : tint > 1.0 ? 1.0 : tint));
  AccentPolicy policy{
      ACCENT_ENABLE_ACRYLICBLURBEHIND,
      2,                                   // 让模糊延伸到客户区
      (alpha << 24) | (0x27 << 16) | (0x1F << 8) | 0x1B,  // #1B1F27
      0,
  };
  WindowCompositionAttributeData data{19, &policy, sizeof(policy)};
  if (!set_accent(hwnd, &data)) return false;

  BOOL dark_flag = dark ? TRUE : FALSE;
  DwmSetWindowAttribute(hwnd, 20, &dark_flag, sizeof(dark_flag));  // IMMERSIVE_DARK_MODE
  return true;
}
```

挂通道的位置在 `FlutterWindow::OnCreate()`，和 `RegisterPlugins` 同级：

```cpp
auto messenger = flutter_controller_->engine()->messenger();
glass_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
    messenger, "caldav_free/window_appearance",
    &flutter::StandardMethodCodec::GetInstance());
glass_channel_->SetMethodCallHandler(
    [this](const auto& call, auto result) {
      if (call.method_name() != "setGlass") {
        result->NotImplemented();
        return;
      }
      const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
      // 读 enabled / dark / tint，随后：
      //   enabled && glass::IsSupported() ? glass::Apply(hwnd, tint, dark)
      //                                   : glass::Restore(hwnd);
      result->Success();
    });
```

**通道契约与 macOS 完全一致**，只多一个字段：

| 字段 | 类型 | macOS | Windows |
|---|---|---|---|
| `enabled` | bool | 用 | 用 |
| `dark` | bool | 选材质 | 选暗色边框 |
| `frost` | double | `alphaValue` | 忽略 |
| `tint` | double | 忽略 | tint alpha |

## 7. Dart 侧改动（约 20 行）

1. `desktop_widget_window.dart`
   - `widgetTintAlpha` getter（公式见第 4 节）；
   - `setWidgetGlass` 增加 `tint` 参数，两个适配器都透传；
   - `supportsNativeGlass`：`host == macos` 改为 `host == macos || host == windows`。
2. 页面层（`desktop_widget_page.dart`）**不动**：深色卡片主题、透明根层、`glassy` 分支都已按「有原玻璃」写好。
3. 测试：`test/desktop_widget_window_test.dart` 增加「Windows 也走玻璃分支」「tint 随滑块单调递增」两条；4 个 fake adapter 补 `tint` 形参。

## 8. 坑（按踩坑概率排序）

1. **Flutter 子窗口刷不透明黑底** —— macOS 上 `FlutterViewController.backgroundColor` 默认黑色，把玻璃整个盖住了，Windows 很可能同构。先试 `window_manager.setBackgroundColor(Colors.transparent)`；不行再考虑把 Flutter 视图设为透明合成。**这是必须先验证的第一个未知数。**
2. **无边框窗口 + 官方 backdrop 不生效** —— `DWMWA_SYSTEMBACKDROP_TYPE` 依赖非客户区/框架，组件模式是 frameless，很可能需要保留 `WS_THICKFRAME`。也是实机确认项。
3. **Win10 拖动掉帧** —— accent policy 的已知问题；必要时 Win10 直接降级不做。
4. **模糊漏到窗口边界外** —— Win10 常见，需要 `SetWindowRgn` 做圆角裁剪，或卡片自带 1px 内描边遮住。
5. **窗口移动/缩放后 tint 丢失** —— 在 `WM_WINDOWPOSCHANGED` / `WM_SIZE` 后重新 `Apply`，但**不要**在拖动过程中反复调用（会抖动）。
6. **系统透明度开关变化** —— 监听 `WM_SETTINGCHANGE`（`SPI_SETCLIENTAREAANIMATION`）与 `WM_DWMCOMPOSITIONCHANGED`，重新探测并降级。
7. **圆角** —— Win11 由 DWM 自动加圆角；Win10 没有，卡片 `ClipRRect(14)` 之外会露出直角窗口底色，观感割裂。

## 9. 实施步骤（在 Windows 机器上按序做）

1. **只验证未知数，不写功能**：空跑现有构建，用 `SetWindowCompositionAttribute` 的独立小工具（或直接改 runner 里加 10 行）确认「窗口能透 + Flutter 内容不是黑底」。这一步决定后面怎么写。
2. 落 `window_glass.h/.cpp` + CMake 挂上 `dwmapi.lib`（`CMakeLists.txt` 里 `target_link_libraries(${BINARY_NAME} PRIVATE dwmapi)`）。
3. 挂 channel，Dart 侧接 `tint` 与 `supportsNativeGlass`，跑通组件模式的开关。
4. 补降级矩阵（第 5 节）与日志（写到 `%TEMP%/caldav_glass.log`，和 macOS 的 `caldav_glass.log` 对齐，便于对照排查）。
5. 按第 10 节验收，再补测试与文档。

## 10. 验收清单

- [ ] 组件模式 100% 透明：能看出壁纸的色块分布，但读不出桌面文件名；
- [ ] 拖动滑块 0% ↔ 100%，面板通透度肉眼可辨（不再是「怎么拖都一样」）；
- [ ] 拖动/缩放窗口：无掉帧、无 tint 丢失、无闪烁；
- [ ] 关闭系统「透明效果」后重启应用：自动退回不透明面板，无黑屏；
- [ ] 完整应用模式：窗口完全不透明，标题栏正常；
- [ ] 远程桌面会话下启动：不崩溃、自动降级；
- [ ] 日志能读出「支持/不支持 + 降级原因」。

## 11. 风险与回滚

- 编译期开关：`windows/runner` 里用 `#ifdef CALDAV_WINDOWS_GLASS` 包住，出问题重编即回滚；
- 运行期开关：`meta` 表加 `desktop_widget_glass`，置 0 时 `supportsNativeGlass` 直接返回 false；
- 任何一步失败都走 `glass::Restore` + `setBackgroundColor(surfaceContainerHighest)`，绝不停在「透明窗口 + 黑内容」的中间态。
