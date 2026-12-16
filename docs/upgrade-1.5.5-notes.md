# RustDesk 定制版 1.5.0 → 1.5.5 升级说明

产物：`build/RestDesk-1.5.5-arm64-custom-release.apk`
分支：`ryh-1.5.5`（已推送 origin）｜旧分支 `ryh` 保持不动，另有中途快照 `wip/1.5.5-attempt`

## 一、这次合了什么

上游 1.5.0(2026-09-30) → 1.5.5(2026-12-08)，跨越 1.5.1 / 1.5.3 / 1.5.4，**282 个提交**，
`libs/hbb_common` 子模块另加 44 个提交（WebSocket 代理、IPv6 CONNECT、中继与配置加固）。

对你有实际价值的部分：

**安全（升级的主要理由）**

- IPC 认证加固：#16755(Windows)、#17235(Unix)、#17455(便携服务模式先认证再发 token)
- 中继只转发该 peer 提供过的地址并绑定 relay uuid：#16858
- 策略更新不得改写敏感配置项 #16696；可信设备 V2 #16548；更新元数据签名校验 #15914
- 通讯录预设密码不再随 sysinfo 上传 #17130；bot token 不落日志 #17375
- Windows 安装脚本保护 #16554/#16562；Linux 切换登录会话时撤销 uinput 连接 #17483；rustls 0.23.46

**移动端体验**

- Android 可直接对 SAF 目录传文件 #16644
- 键盘权限强制与输入服务状态同步 #17061/#17064（影响"输入法"tab）
- 按键栏移出画布手势区 #17379（与本地改动重叠，见下）
- 虚拟鼠标手柄与远端指针对齐 #17108；悬浮按钮松手不再补发迟到 mouse-down #16541
- Android >1MB 剪贴板崩溃 #16767；帧释放前拷贝 #16827；文件管理器底部弹层避让导航栏 #17393
- 滚动后重编码静态帧提升清晰度 #16128；MediaCodec 静态刷新预算 #16579
- 新增：键盘快捷键体系（`shortcut_model.dart` + 移动端快捷键页）——和本地"快捷键"面板并存，不冲突

**顺带可用**

- 新增 built-in option 可隐藏工具栏项：#17318/#17442/#17092/#16968
  （`kOptionHideToolbarDisplaySettings` / `KeyboardSettings` / `VoiceCall`），
  以后裁剪 UI 可走上游开关，不必再改 Dart。

## 二、冲突处理（共 3 处实质冲突）

1. **画布 Stack vs 上游 `withKeyHelpTools()`**：保留本地 `Stack`（承载悬浮旋转按钮 + 横屏键盘面板），
   把上游的 `withKeyHelpTools(...)` 放进 `Positioned.fill` 内层。KeyHelpTools / CursorPaint /
   FloatingMouse 的层级关系维持上游语义。
2. **本地删掉的 `getBodyForMobile()` 里的 KeyHelpTools**：上游 1.5.5 已把它移出到
   `withKeyHelpTools()`，且 gating 与本地 `1d83777` 一致（`keyboardVisibilityController.isVisible && (_showEdit || …)`），
   因此本地那份删除被上游取代，只在 `withKeyHelpTools()` 上补了横屏隐藏的门禁。
3. **`.gitignore`**：上游新增 `flutter/*.sh`、`.worktrees/`，与本地 `.jks` 忽略并存。

`pubspec.lock` 冲突用上游版本，再由本机 `pub get` 重解析（22 个次版本升级 + 镜像 URL）。

## 三、顺手修掉的老问题

`src/lang/*.rs` 里加的三个语言键**从来没生效过**：`jniLibs` 里的 `librustdesk.so` 是官方二进制，
查不到 fork 新增的键就回退英文，所以横屏面板三个 tab 一直显示英文。
现在文案迁到 `flutter/lib/mobile/widgets/keyboard_panel.dart`（简/繁/英，跟随应用内语言 → 系统语言），
`src/lang/` 回到**零改动**，以后每次跟进上游这一目录不再冲突。

## 四、构建链路修正

`build_android_custom.sh` 现在按 `Cargo.toml` 自动选版本，顺序是：

1. 从 `rustdesk-<ver>-aarch64-signed.apk` 取 so，**按 CRC** 判断是否需要替换（旧版只比大小）
2. `flutter_rust_bridge_codegen` 重生成 `generated_bridge.dart`
3. `python tools/fix_generated_bridge.py` 修正 frb 1.80.1 在本机把 bool/i64/usize 映射错的问题
4. **重跑 `dart run build_runner`**（本轮新增，见下）
5. 校验 Dart 引用的 native 符号在 so 里都存在，缺就中止，不出崩溃包
6. `pub get` → `build apk` → 复制到 `build/`

> 第 4 步是这次踩到的坑：codegen 内部的 build_runner 跑在"修复前"的 bridge 上，
> 残留的 `generated_bridge.freezed.dart` 里 `EventToUI.texture` 的 bool 字段仍是
> `NativeFunction<Int Function(Pointer<Int>)>`，`assembleRelease` 直接编译失败。

## 五、出包自检结果（已完成）

| 项 | 结果 |
| --- | --- |
| 包名 | `com.carriez.flutter_hbb.custom`（与旧包一致） |
| 版本 | versionName `1.5.5` / versionCode `73`（旧包 68 → **可直接覆盖安装，不掉数据**） |
| 应用名 | `RustDesk (RYH)` |
| ABI | arm64-v8a |
| 签名 | SHA-256 `83d59fce…c5ed`，与旧包、与 `rustdesk-custom.jks` 完全一致 |
| `librustdesk.so` | CRC `0x5f3e1e06` 与官方 1.5.5 APK 逐字节一致 |
| FFI 一致性 | 脚本校验 320 个 `wire_/ffi_/rustdesk_` 符号，仅 `rustdesk_core_main_args`、`rustdesk_is_disable_installation` 缺席（Android 走不到）；另 3 个 Mac/Windows 专用查找不在检查范围，且懒解析不影响启动；317 个 `flutter_ffi` 函数全覆盖 |
| 上游新代码 | Dart 快照内含 `mobile_keyboard_shortcuts`、`Pass-through to remote` 等 1.5.5 符号 |
| 本地文案 | Dart 快照内含 `输入法`/`快捷键`/`电脑键盘`（旧包不含，印证第三节的结论） |
| 包体 | 29.36 MB（1.5.0 定制版 28.79 MB） |

> 第六节的旋转按钮改版已重新出包（sha256 前缀 `d30a59b5…`，29,357,215 字节），
> 并额外核验了三个图标字形未被 MaterialIcons tree-shaking（1.6 MB → 23 KB）剔除、
> 旧文案 `跟随传感器` / `Follow sensor hint` 已不在包内。

## 六、旋转按钮改版（实测反馈）

旧版行为（上一轮文档把它描述成“锁横 → 锁竖 → 跟随传感器”三态循环，错的）：

- 单击只在横/竖两态之间切，`followSensor()` 只挂在**长按**上，根本进不到那个循环里；
- 图标用 `MediaQuery.orientation` 反推，所以它既不是“当前状态”也不是稳定的“下一动作”
  （横屏时显示“锁竖屏”，竖屏时显示“旋转”），真正的第三态“跟随传感器”在图上完全看不出来；
- 图标尺寸不一致是真实的：MaterialIcons 实测墨迹 `screen_rotation` 占 100%×100% em，
  而 `screen_lock_portrait` / `screen_lock_landscape` 只占 92%×59%，同一 `size: 22` 下视觉面积差 1.84 倍。

现在：

- `SessionOrientation` 改成显式策略 `OrientationMode { auto, landscape, portrait }` + `ValueNotifier`，
  图标/文案读的是**当前策略**，不再从屏幕几何反推；
- 单击按 自动旋转 → 横屏 → 竖屏 循环，长按一步回自动旋转，两种操作都带 toast 反馈；
- 按钮改成胶囊形（112×40）图标 + 文字，图标装在固定 22×22 盒子里，切换时文字不会左右跳；
- 图标按墨迹面积归一化：`screen_rotation` 缩放 √(0.543/1.0) ≈ 0.74，三态视觉重量对齐；
- `auto` 排除了 `portraitDown`，避免画布倒立；
- 文案进 `flutter/lib/mobile/widgets/fork_i18n.dart`（与键盘面板共用），`src/lang/` 继续零改动；
- 出包核验：三个图标字形都没被 MaterialIcons tree-shaking 弄掉，包内含
  `自动旋转 / 横屏 / 竖屏 / 屏幕方向`。

## 七、建议的真机回归清单（按优先级）

1. **覆盖安装**：不卸载旧版直接装，确认会话记录/ID/设置保留
2. **横屏键盘面板**：三个 tab 切换；"电脑键盘"按 Ctrl/Alt/Win 组合是否传到远端；关闭面板后修饰键是否残留（`resetModifiers`）
3. **输入法 tab**：中文输入法连续输入、括号等成对标点（上游注释提到 `()` → `(a)` 会误发 `)` 的已知问题）、回车与退格
4. **画面与点击**：横屏缩放后单指平移、点击落点是否精确（本地浮层方案与上游 #17379 叠加处，风险最高）
5. **旋转按钮**（本轮已改版，见下节）：单击 自动旋转 → 横屏 → 竖屏 三态循环，长按直接回自动旋转；
   退出会话后返回文件页是否恢复竖屏
6. **键盘收起**：横屏收起软键盘后，按键栏是否还会残留挡点击
7. **文件传输**：Android 端 SAF 目录直接传文件（新增能力）
8. **中继/直连**：自建服务器下验证直连成功、断网回落到中继（hbb_common 的 WebSocket/UDP 改动较多）
9. **剪贴板**：>1MB 文本/文件复制粘贴不再崩（#16767）
10. **画质**：滚动窗口后的清晰度（#16128）

## 八、两个入口，别弄反

**日常改代码（改文案、改面板、修 bug）→ 只出包，不同步上游：**

```
tools/重新出包.sh              # 当前代码树 → APK → 自检，全程不碰 git
tools/重新出包.sh --skip-bridge # 没改 src/flutter_ffi.rs 时跳过 bridge 重生成，快很多
tools/检查APK.py build/xxx.apk  # 只自检一个已存在的 APK
```

**只有确实要跟上游新版本时 → 才用跟进脚本（建议由人主动发起）：**

```
tools/跟进上游版本.sh 1.5.6              # 拉 tag → 建分支 → 重放定制 → 委托重新出包.sh
 tools/跟进上游版本.sh --dry-run 1.5.6    # 只看计划，会顺手确认上游有没有这个 tag
```

跟进脚本常用选项：`--from <分支>`（默认取版本号低于目标、且最高的 `ryh*` 分支）、
`--no-build`（只到代码层）、`--skip <sha>`、`--resume`（手解冲突后续跑）、`--push`、`--no-proxy`。
默认代理 `127.0.0.1:7897`，只在直连失败时启用。

能自动消解的冲突：`flutter/pubspec.lock`（取上游，背后再 `flutter pub get` 重解析并提交）、
`.gitignore`（两侧规则按并集合）、只动 `src/lang/` 的提交（取上游，因为官方 so 里本来就不生效）。
其余（主要是 `remote_page.dart` 等 Dart 逻辑）会停下来列清 UU 文件，等手工合完 `--resume`。

自检（`tools/检查APK.py`，两个脚本共用）覆盖：包名/版本/ABI、versionName 与代码树是否一致、
签名是否与旧定制包同证书（决定能不能覆盖安装）、`librustdesk.so` 与官方同版本 APK 的 CRC 比对、
`generated_bridge.dart` 引用的 native 符号是否都在 so 里、定制文案是否真的进了 `libapp.so`。
任一项不合格则退出码非 0。

> 实测记录：`tools/重新出包.sh` 完整链路（so → codegen → build_runner → gradle → 自检）已实跑通过，
> 产物 29,357,215 字节、自检全绿；`tools/检查APK.py` 拿旧 1.5.0 包做反向测试能正确报错
> （versionName 不匹配 + 定制文案全缺）。
> 跟进脚本拿 1.5.4 当靶子跑过 `--dry-run` / `--no-build` / `--skip` / 冲突中止 / `--resume`，
> 其中 `.gitignore` 并集与 `src/lang` 取上游两条自动消解路径已实跑触发；
> `pubspec.lock` 单独冲突（只改锁文件的提交）在本仓库定制史上没出现过，该分支仅经代码路径确认。

## 九、已知取舍

- 本地"键盘/按键栏为浮层、画布不被压缩"与上游"画布随键盘缩小"是两套思路，本次保留本地方案，
  只把上游新增层嵌进本地结构；若测试中发现输入时画面跳动，优先看这一处。
- `libs/hbb_common` 子模块已随上游切到 `4aa4ed2`；本机不重编 Rust，只影响 `cargo metadata` 解析。
- 未提交到 `flutter/` 的生成物（`generated_bridge.dart`、`.freezed.dart`、`jniLibs/*.so`）仍按上游 `.gitignore` 忽略，
  换机器时跑一次 `tools/重新出包.sh` 就能重建整套（拉 so → 重生成 bridge → 出包 → 自检）。

内容由AI生成

---
AIGC:
  Label: "1"
  ContentProducer: 001191340100MA8QP9WJ5400000
  ProduceID: 86d608e4-93bb-45c3-baff-b10c84e69540:e5988794-355b-4184-8244-91f5b90cf5da
  ReservedCode1: ""
  ContentPropagator: 001191340100MA8QP9WJ5400000
  PropagateID: 86d608e4-93bb-45c3-baff-b10c84e69540:e5988794-355b-4184-8244-91f5b90cf5da
  ReservedCode2: ""
---
