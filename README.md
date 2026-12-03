# 标签寻物 App（Flutter · 手机直连模式）

手机直扫周边 X5 系列 BLE 标签：测试列表仅显示 RDL 前缀设备，点进标签后 GATT 直连，可触发声光报警、读取参数，并打开独立的距离测算页面。本模式不接网关/云端，手机端不做二维坐标解算；距离仅为连接 RSSI 经实测标定后的粗略估算，不是 UWB 精确查找。

## 目录结构

### 当前启用

```
lib/
├─ main.dart                        启动，注入扫描服务
├─ models/tag_device.dart            标签观测模型（身份、RSSI、信号档位）
├─ services/ble_scanner.dart         扫描保活 + iBeacon 帧解析 + 设备引用缓存
├─ services/tag_gatt.dart            GATT 直连、命令写入、连接 RSSI 读取
├─ services/distance_measurement_controller.dart  单飞轮询、失效处理、两点标定采样
├─ services/distance_profile_store.dart           本机按标签保存标定
├─ positioning/rssi_distance_estimator.dart      稳健滤波、质量/趋势、路径损耗估算
└─ ui/
   ├─ tag_list_page.dart             周边标签列表（仅 RDL 前缀）
   ├─ tag_detail_page.dart           连接、报警、读参、独立测距入口
   └─ distance_measurement_page.dart 距离、RSSI 曲线、质量与两点标定
docs/标签与方案参数.md               硬件规格、广播帧、GATT 命令表、网关指令格式
platform/android_permissions.xml     AndroidManifest 需要的权限片段
```

### 保留备用（未被主入口引用）

`config/`、`models/anchor.dart`、`models/observation.dart`、`models/fix.dart`、`math/`、`positioning/` 中原有的三边定位模块、`ui/positioning_page.dart`、`ui/floor_plan_painter.dart`、`ui/calibration_page.dart`、`assets/config/beacons.json` 是另一套「固定锚点 + 手机三边定位」的实现，当前路线未启用；新的单标签测距已启用 `rssi_distance_estimator.dart`，并复用原有 `path_loss.dart` 的两点拟合公式。注意：这套旧模块引用的是改造前的扫描接口（`BeaconScanner` / `BeaconObservation`），后续接回时需要先把它适配到新的 `BleScanner` / `TagDevice` 接口。

## 跑起来

前提：Flutter 3.22+、Android SDK、真机（模拟器没有蓝牙）。

```powershell
cd D:\桌面\Play
flutter create --project-name ble_positioning --platforms android,ios .
flutter pub get
flutter run
```

`flutter create` 只补平台目录，不会覆盖已有 `lib/`、`pubspec.yaml`。

### Android 权限

把 `platform/android_permissions.xml` 的权限块合并进 `android/app/src/main/AndroidManifest.xml`，并确认 `minSdkVersion >= 21`。

### iOS 权限

`ios/Runner/Info.plist` 增加：

```xml
<key>NSBluetoothAlwaysUsageDescription</key>
<string>用于扫描周边蓝牙标签并连接控制</string>
<key>NSLocationWhenInUseUsageDescription</key>
<string>用于蓝牙标签扫描</string>
```

## 标签与命令对照

- 出厂 UUID：`FDA50693-A4E2-4FB1-AFCF-C6EB07647825`，Major 1，Minor 2，连接密码 `123456`。
- 身份识别优先用扫描响应 MAC；解析到 iBeacon 帧时附带 major/minor/UUID。
- GATT 命令字见 `docs/标签与方案参数.md` 第 4 节；当前实现了 `0x30`（触发报警）和 `0x15`（读参数），其余改功率、间隔、密码、MAC 的命令字已在 `tag_gatt.dart` 注释中预留。
- 服务/特征 UUID 以设备实际服务表为准；连接后按「可写 / 可通知」特征自动发现，不硬编码 OCR 抄录的 UUID。

## 使用流程

1. 打开 App → 开始扫描，列表按 RSSI 从强到弱排列，档位分「很近 / 近 / 中等 / 较远」，只反映信号强弱，不换算米数。
2. 点目标标签进入详情 → 连接。
3. 「触发声光报警」下发 `0x30`，标签蜂鸣器 + LED 指示；「读取参数」下发 `0x15`，回包显示在连接日志。
4. 报警指令写入成功后，按钮禁用 20 秒并显示“可再次触发（20秒）”至“可再次触发（1秒）”，到期恢复“触发声光报警”。发送中也禁止重复点击；写入失败不进入冷却。同一标签的冷却在返回列表、重新进入或断线重连后仍保留（不跨 App 进程重启），不同标签互不影响。
5. 当前真机报警约 20 秒自动结束（以实际固件为准）。商家协议没有关闭报警参数，代码不提供关闭接口或操作。倒计时仅表示操作冷却，不是设备状态回执；断开连接不代表报警已经停止。

## 距离测算

连接设备后点击「距离测算 · 实时 RSSI / 两点标定」，进入独立页面。每秒读取连接 RSSI，不依赖扫描列表缓存。

- 首次使用先在准确的 1 米、3 米位置各采集 20 个有效样本（每点先静置 3 秒）。未标定时只显示信号及变化趋势，不显示假定米数。
- 标定后使用 5 点中值 + 自适应 EMA，按原始波动评估质量；预热、不稳定、读取失败或数据过期时不显示距离。稳定后显示粗略米数及信号波动映射范围。
- 标定按标签保存在当前手机；切换到后台暂停采样并取消未完成标定，恢复后重新预热。返回详情页只停止采样，不断开原连接。
- 详见 [距离测算与标定](<docs/距离测算与标定.md>)。新依赖 `shared_preferences` 需要重新执行 `flutter pub get` 并完整编译安装。

## 已知限制

- 列表 RSSI 只用于排序和档位提示；独立测距页的米数仍是粗估。近场（0.5m 内）受天线耦合、握持姿态影响大，墙体、人体和金属反射也会造成无法仅靠滤波消除的系统偏差。
- **iOS 拿不到 iBeacon 厂商数据帧**：CoreBluetooth 会过滤，iOS 端只能靠设备名/MAC 识别；要在 iOS 上解 UUID/major/minor 需要走 `flutter_beacon`（CoreLocation）。
- 直连依赖标签在扫描范围内；离开范围后列表条目保留为最后一次观测，重连需重新扫描。
- 若标签开启连接密码，首次连接走系统配对流程；密码修改命令 `0x18` 尚未接入界面。
- 多标签同区密集上报时，Android 扫描间隔与去重由系统调度，列表更新频率受广播间隔（默认 1s）限制。
