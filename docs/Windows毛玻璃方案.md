# Windows 组件毛玻璃方案

> 状态：**已实施**。macOS 侧为 `NSVisualEffectView` 深色烟熏；Windows 侧为
> `SetWindowCompositionAttribute` 的 acrylic / `DWMWA_SYSTEMBACKDROP_TYPE`，
> 代码在 `mobile/windows/runner/window_glass.*`。
>
> 2026-12-05 修掉三个实测问题：
> 1. **开了磨砂没有任何变化** —— 无边框窗口没有 frame，材质应用成功但没地方
>    合成。`glass::Apply()` 现在先 `DwmExtendFrameIntoClientArea(-1)` 把 frame
>    铺满客户区，再落材质；`Restore()` 把 margins 归零。
> 2. **100% 透明度还是一块浅色板** —— DWMSBT 不能染色，浓度跟的是**系统**
>    的浅色/深色模式：浅色 Windows 上给深色卡片一块乳白板，任何滑块值都救
>    不回来。
> 3. **透明感不足（还是中灰板）** —— 换成 accent acrylic 之后卡片依旧是一块平色（实机取样 RGB(78,80,83)，标准差 1.3，而背后壁纸是暖橙照片）。用一个不含 Flutter 的 Win32 探针逐组合实测，根因是 **`AccentFlags` 带了 `DrawToClient(2)`**：材质会把自己那层浓染色画进客户区，再叠我们的 tint，等效 `壁纸 × 0.21 + #202020`。改成 `AccentFlags = 0` 之后，材质只负责模糊、tint 完全由 `GradientColor` 决定，实测值与公式吻合（见 §3.1）。
> 4. **早先用 Dart 暗烟层（黑 0.30..0.62）
>    去压那块乳白板，实机取样背景是平色 RGB(105,110,108)，壁纸一点没透出来：
>    窗口层一层材质 + 内容层一层黑，等于双重遮挡。现在改为 **accent acrylic
>    主路径**（可染色，深色烟熏和滑块 alpha 都由它承担），Dart 侧不再叠黑；
>    DWMSBT 仅作 accent 被拒时的兜底。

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
| Windows | `DwmExtendFrameIntoClientArea(-1)` + `SetWindowCompositionAttribute` + `ACCENT_ENABLE_ACRYLICBLURBEHIND`（主路径，可染色）/ `DWMWA_SYSTEMBACKDROP_TYPE`（`DWMSBT_TRANSIENTWINDOW`，accent 被拒时兜底） | `mobile/windows/runner/window_glass.cpp`、`flutter_window.cpp` |

两端共用通道 `caldav_free/window_appearance`，Dart 侧只多一个 `tint` 字段，页面层
（深色卡片主题、透明根层、降级分支）**不用按平台分叉**，也不再有任何一层
「暗烟」黑布。

**Windows 默认开启**：材质失败时 `setGlass` 返回 false，适配器把能力置 false，
卡片自动退回不透明面板，所以默认开启是安全的。旧版本存下的「关闭」偏好会由
`desktop_widget_glass_rev` 版本戳重置一次——那时候点关闭只是为了躲开一个不生效的
开关，不能让它把修复后的效果继续锁死。

## 3. 技术选型

| 方案 | tint 可控 | 稳定性 | 结论 |
|---|---|---|---|
| `DwmSetWindowAttribute` + `DWMWA_SYSTEMBACKDROP_TYPE`（`DWMSBT_TRANSIENTWINDOW`） | ❌ 材质固定，跟**系统**浅色/深色模式走 | 官方 API、不掉帧 | **兜底**：浅色 Windows 上给深色卡片一块乳白板，滑块完全失效（实机证实），只在 accent 被拒时用 |
| `SetWindowCompositionAttribute` + `ACCENT_ENABLE_ACRYLICBLURBEHIND` | ✅ `GradientColor` 带 alpha | 私有 API；Win10 拖窗掉帧（Win11 已修） | **主路径**（试过 Win11 build 26300 可用）：深色烟熏与透明度滑块都靠它，壁纸颜色真的透得出来 |
| `flutter_acrylic` 插件 | ✅ | 现成 | **不采用**：它要求接管 macOS 的 `contentViewController`，会和已修好的原生层级互斥 |

实现方式：`glass::Apply()` 一律**先试 accent policy**（先 `ClearModernBackdrop`
避免两种材质叠加），成功即返回；只有被拒时才回落到官方 backdrop。日志里记录实际
生效的材质，判断现场用的是哪条路径就靠这一行：

```
[TEMP]/caldav_glass.log
capabilities build=26300 accentApi=yes composition=yes transparency=yes supported=yes material=dwm-transient
apply ok material=accent tint=0.34 alpha=87 frame=yes
```

### 3.1 AccentFlags 必须是 0

`WCA_ACCENT_POLICY.AccentFlags` 里那个 "draw to client" 位（2）不是「把模糊铺满客户区」
那么简单：它会让材质**再画一层自己的系统染色**（暗色主题下约 `#202020`、α≈0.8）。于是
无论 `GradientColor` 的 alpha 怎么调，卡片都是 `壁纸 × 0.21 + 深色`，看起来就是一块中灰板。

用不带 Flutter 的探针在同一块壁纸上实测（build 26300，基准：壁纸 163,118,93）：

| 组合 | 结果 | 结论 |
|---|---|---|
| 经典 blur(3) + flags 2 | 10,8,7 | 全黑，不可用 |
| acrylic(4) + flags 0 + tint 0 | 163,118,93 | 纯模糊，壁纸颜色 100% 保留 |
| acrylic(4) + flags 0 + tint 0.34 | 116,88,74 | `0.66×壁纸 + 0.34×#1B1F27`，与设计公式一致 |
| acrylic(4) + flags 2 + tint 0.34 | 75,49,36 | 材质染色叠加，中灰板 |

所以 `glass::Apply()` 固定用 `AccentFlags = 0` + `ACCENT_ENABLE_ACRYLICBLURBEHIND`。

判读现场效果最可靠的办法不是肉眼看截图，而是**取色对公式**：组件内部色块应当约等于
`(1 - tint) × 模糊后的壁纸 + tint × #1B1F27`。有一组实机数据（tint 0.34，壁纸 183,122,74）：
卡片 100.8,75.9,58.9，公式推算 108.6,76.9,53.8 —— 吻合，说明壁纸真的透出来了。

## 4. 参数映射

Windows 没有「磨砂强度」，只有 tint 颜色的 alpha。滑块语义按下面的公式换算：

```
widgetTintAlpha = 0.34 + 0.42 * widgetOpacity      // 0.34 .. 0.76
```

- 100% 透明（`widgetOpacity = 0`）→ tint 0.34：薄薄一层深色烟熏，壁纸的颜色和
  明暗都能看出来，白字在模糊壁纸上仍然压得住；
- 0%（实心卡片）→ tint 0.76，几乎不透，卡片自身 alpha 也拉满。

**只有这一层。** 之前 Dart 侧额外叠过一层黑色 `widgetGlassSmoke`（0.30..0.62）
去压 DWMSBT 的乳白板，结果窗口层材质 + 内容层黑布双重遮挡，100% 透明反而成了
一块中灰板（实机取样 RGB(105,110,108)）。tint 可染色之后这层黑布就没有存在意义
了，只会把刚透出来的壁纸再糊回去，所以删除。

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

Windows 还多一个探测方法 `glassSupported`（无参数，返回 bool），对应
`glass::IsSupported()`；macOS 侧对该方法返回 `FlutterMethodNotImplemented`，
Dart 只在 Windows 上调用。

## 7. Dart 侧改动（已落地）

1. `desktop_widget_window.dart`
   - `widgetTintAlpha` getter（`0.34 + 0.42 * widgetOpacity`）：深色烟熏的
     唯一来源，透传给 accent 的 `GradientColor` alpha；
   - 删除 `widgetGlassSmoke` getter 和页面里的黑布层（双重遮挡，见 §4）；
   - `glassOnByDefault` 在 Windows 也返回 true，配合 `desktop_widget_glass_rev`
     重置旧偏好；
   - `setWidgetGlass` 增加 `tint` 参数并返回 bool，三个适配器都透传；
   - `supportsNativeGlass` 改为「能力 × 用户偏好」：`canOfferGlass` 是能力，
     `supportsNativeGlass` 额外叠加 `meta.desktop_widget_glass`；
   - `probeGlass()` 在首帧后调用一次，探测结果变化会 `notifyListeners()`，
     卡片据此在深色烟熏主题与不透明浅色面板之间切换；
   - 原生开启失败时适配器自行降级（`supportsNativeGlass=false`），UI 回落
     到不透明面板，不会出现「白字压在没模糊的黑窗上」。
2. 页面层 `desktop_widget_page.dart`：
   - 头部新增「窗口磨砂」开关（仅 `canOfferGlass` 时出现）；
   - 无原生玻璃时内容不透明度下限从 0.40 提到 0.72——100% 透明度时不再是一
     片读不出的灰字。
3. 测试：`test/desktop_widget_window_test.dart` 的 `native glass` 组覆盖
   「平台默认关闭 → 手动开启 → 持久化」「不支持时不发通道调用」「tint 随滑块
   单调递增」「原生拒绝后回落不透明」；4 个 fake adapter 补 `tint` 形参与
   `probeGlass`。

## 8. 坑（按踩坑概率排序）

1. **Flutter 子窗口刷不透明黑底** —— macOS 上 `FlutterViewController.backgroundColor` 默认黑色，把玻璃整个盖住了，Windows 很可能同构。先试 `window_manager.setBackgroundColor(Colors.transparent)`；不行再考虑把 Flutter 视图设为透明合成。**这是必须先验证的第一个未知数。**
2. **无边框窗口 + 官方 backdrop 不生效** —— `DWMWA_SYSTEMBACKDROP_TYPE` 依赖非客户区/框架，组件模式是 frameless，很可能需要保留 `WS_THICKFRAME`。也是实机确认项。
3. **Win10 拖动掉帧** —— accent policy 的已知问题；必要时 Win10 直接降级不做。
4. **模糊漏到窗口边界外** —— Win10 常见，需要 `SetWindowRgn` 做圆角裁剪，或卡片自带 1px 内描边遮住。
5. **窗口移动/缩放后 tint 丢失** —— 在 `WM_WINDOWPOSCHANGED` / `WM_SIZE` 后重新 `Apply`，但**不要**在拖动过程中反复调用（会抖动）。
6. **系统透明度开关变化** —— 监听 `WM_SETTINGCHANGE`（`SPI_SETCLIENTAREAANIMATION`）与 `WM_DWMCOMPOSITIONCHANGED`，重新探测并降级。
7. **圆角** —— Win11 由 DWM 自动加圆角；Win10 没有，卡片 `ClipRRect(14)` 之外会露出直角窗口底色，观感割裂。
8. **卡片内的深色主题会被 State 方法绕过** —— 深色主题只挂在 `Builder` 提供的
   `context` 上，`State` 的 `this.context` 之上仍是外层应用主题（用户可能是浅色
   壳）。任何各自 `Theme.of(context)` 的辅助方法（输入框、区块）必须显式接收
   `_buildCard` 的 `context`，否则输入文字是近黑色，压在深色磨砂上看不见。
   2026-12-05 实测：输入框黑字就是这个原因，`appBrightness: light` 的 widget
   test 现在会锁死这条。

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

- 运行期开关：`meta` 表加 `desktop_widget_glass`，置 0 时 `supportsNativeGlass` 直接返回 false
  ——**Windows 默认就是 0**，卡片头部「窗口磨砂」图标开启，出问题再点一次即回到不透明面板；
- 原生拒绝（`setGlass` 返回 false 或抛异常）时适配器自己把能力置 false，UI 自动回落，
  绝不停在「白字压黑窗」的中间态；
- 编译期回滚：删掉 `CMakeLists.txt` 里的 `window_glass.cpp` 即可，Dart 侧只会把
  `glassSupported` 当成失败处理。

## 12. 圆角窗口区域（已实施）

卡片用 `ClipRRect(14)` 画圆角，但**窗口本身是矩形**，四角会露出窗口底色（开了磨砂后就是
一层深色直角）——用户截图反馈的「圆角边上还有黑色直角」就是这个。

```cpp
// flutter_window.cpp
void FlutterWindow::ApplyCornerRegion(double radius) {   // radius 是逻辑像素
  if (radius <= 0) { SetWindowRgn(GetHandle(), nullptr, TRUE); return; }
  RECT r; GetWindowRect(GetHandle(), &r);
  const UINT dpi = GetDpiForWindow(GetHandle()) ?: 96;
  const int d = int(radius * 2 * dpi / 96.0 + 0.5);      // 需要的是椭圆直径
  HRGN region = CreateRoundRectRgn(0, 0, r.right-r.left+1, r.bottom-r.top+1, d, d);
  if (SetWindowRgn(GetHandle(), region, TRUE) == 0) DeleteObject(region);
}
```

要点：

- 通道方法 `setWindowRegion {radius}`，Dart 传逻辑半径（与卡片 `ClipRRect` 同源：
  `DesktopWidgetController.widgetCornerRadius = 14`）；
- 区域坐标是**窗口像素**，`WM_SIZE` 后必须重建，否则缩放后会把卡片切掉；
- 离开组件模式要 `radius: 0` 清区域，否则整个应用窗口都被圆角裁掉；
- `SetWindowRgn` 成功后区域句柄归窗口所有，**不能再 DeleteObject**。

### 12.1 磨砂开启后区域会被 DWM 忽略（2026-12-05 修复）

开磨砂之后四角又变回直角（用户截图确认）。原因不是区域算错，而是**区域和扩展边框不能
共存**：`glass::Apply()` 为了能合成材质，调了 `DwmExtendFrameIntoClientArea(-1)` 把整个客户区
交给 DWM，此时 DWM 按**窗口矩形**合成材质，`SetWindowRgn` 完全不起作用（探针实测：设了
`SetWindowRgn` 且返回 1，四角像素与不设时一模一样）。

所以圆角要按材质状态换用不同原语，`FlutterWindow::SyncCornerShape()` 负责这个选择：

| 状态 | 圆角实现 | 半径 |
|---|---|---|
| 不透明卡片 | `SetWindowRgn` + `DWMWCP_DONOTROUND` | 精确 14（Dart 与区域同源） |
| 玻璃卡片 | `DWMWA_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND`，区域**保留** | 系统固定 8 DIP |
| 完整应用 | 清区域 + `DWMWCP_DEFAULT(0)` | 恢复系统默认（Win11 自带圆角） |

对照组实测（同一探针窗口，acrylic + tint 0.87）：

| 组合 | 左上角 2px 处像素 | 结论 |
|---|---|---|
| 只设 `SetWindowRgn`（直径 42） | 147,149,151（与不设完全一致） | 区域被忽略，仍是直角玻璃 |
| `DWMWCP_ROUND` | 175,175,176（窗口外桌面） | 真的被裁掉了，露出桌面 |
| 两者都设 | 175,175,176 | 有效的是系统圆角偏好 |

玻璃分支**不清除区域**：`SetWindowRgn(nullptr)` 会重建窗口表面，把已经生效的 accent 材质
打回「对黑底合成」（卡片变成近黑的 #1B1F27，而日志仍写 `apply ok`）。保留 14 的区域没有
副作用——系统的 8 DIP 圆弧更紧，视觉上以它为准。

顺序同样重要：`SetWindowRgn` 会重建表面并丢掉材质，所以一律**先定形状、后上材质**
（`setGlass` / `WM_SIZE` 两个入口都按这个顺序写）。

因为系统圆角只有 8 DIP（随 DPI 缩放，逻辑尺寸恒为 8），Dart 侧在 **Windows + 玻璃**
时把卡片自己的 `ClipRRect`/描边半径同步成 `widgetGlassCornerRadius = 8`，否则卡片的
1px 描边圆弧会被窗口裁在 6px 之外，拐角处出现一小段没有描边的缺口。macOS 不受影响，
仍用 14（窗口圆角由系统自己画）。

`SyncCornerShape()` 在三个时机调用：`setWindowRegion`、`setGlass`（材质切换的同一次调用，
避免圆角闪一帧）、`WM_SIZE`（区域按新尺寸重建 / 系统圆角保持）。

> 测量陷阱：判断「壁纸到底透没透」时，取样点必须落在**亮壁纸**上。组件一半压在深色
> 窗口上时，固定坐标取样会读到 (7,8,9) 这种近黑色，看起来像材质失效，实际是背后的
> 窗口本来就黑。

Windows 10 没有 `DWMWA_WINDOW_CORNER_PREFERENCE`，调用会被拒绝——玻璃态下就是直角，
这是已知限制（见 §13）。

## 13. 实机已知限制

- Flutter 的 Windows 子窗口默认铺满客户区，圆角靠窗口区域裁，没有 macOS 那种系统阴影；
- accent policy 是**私有 API**，微软没有任何兼容承诺；一旦某版 Windows 拒收，
  代码会回落到官方 `DWMSBT_TRANSIENTWINDOW`，那时光栅变成乳白/中灰板（可读但
  不透壁纸），日志会写 `material=dwm-transient`；
- Win10 上 accent policy 的唯一已知问题是拖动掉帧（微软在 Win11 修复）；
- 组件浮在**纯色窗口**上时，模糊后的背景本来就是一片平色，看起来仍像「一块板」——
  这是物理正确的结果，不是材质失效；把它拖到壁纸上就能看到颜色和明暗；
- 玻璃态的圆角由系统固定为 8 DIP（`DWMWCP_ROUND`），比不透明状态的 14 略紧；Windows 10
  上该属性不存在，玻璃态只能是直角。
- tint 下限 0.34：再薄壁纸颜色更明显，但深色主题的白字会开始糊在浅色壁纸上。

