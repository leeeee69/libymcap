# libymcap — 一米(VCam) 抖音取帧补丁 dylib

## 它解决什么

一米 v5.0.502 在抖音 41.x 上 hook 到 `IESMMCaptureKit` 的
`captureOutput:didOutputSampleBuffer:fromConnection:`，但交付的 CMSampleBuffer
取不到 imageBuffer（日志 `cam=0x0`、`hostPull=0.0/s`），所以替换不生效。

本库在**最外层**再包一层该 delegate 方法：
1. 用 `[VCamManager.shared.pipeline copyReadyNV12ForCamera]` 取一米自己的最新帧；
2. 用入参 sampleBuffer 的 format description + timing 调
   `CMSampleBufferCreateReadyWithImageBuffer` 重建一帧；
3. 把新 buffer 交给下一层（一米自己的 swizzle → 抖音原实现）。

不需要 substrate（纯 objc runtime 方法替换），适配全能签/无越狱注入。

## 构建

GitHub Actions（macOS runner 自带 Xcode / iphoneos SDK）：

- push 到 `main` 或手动触发 `build-libymcap`
- 产物：Actions run → Artifacts → `libymcap-dylib` → `libymcap.dylib`

本地（Mac）：

```bash
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=13.0 -isysroot "$SDK" \
  -dynamiclib -O2 -fobjc-arc \
  -framework Foundation -framework CoreMedia -framework CoreVideo -framework AVFoundation -framework UIKit \
  -o libymcap.dylib src/libymcap.m
codesign -f -s - libymcap.dylib
```

## 安装（全能签）

注入顺序无关，但要**两个都注入**：
1. `libYM-v5.0.502-patched-v6.dylib`（授权面补丁版）
2. `libymcap.dylib`（本库）

重签全部 Mach-O → 安装 → 开播。

## 日志判据（i4Tools 实时日志，过滤 libymcap/VCam）

- `[libymcap] installed on IESMMCaptureKit` → hook 装上
- 画面替换生效 → 日志里 `cam=0x0` 仍会出现（那是一米自己的诊断），但抖音预览会变成所选视频
- 若出现 `[libymcap] loaded` 但无 `installed` → 类名不对（换 `AVCaptureVideoDataOutput` 分支已在代码里兜底）

## 已知风险

- 一米每次重装 hook（`HOSTCB` 周期）可能把我们这一层覆盖，代码里 6 秒内重试 12 次；若仍被覆盖，需要再加周期守护。
- `copyReadyNV12ForCamera` 返回的 buffer 生命周期按 +1 处理（名字含 copy），若实机崩溃可改为 `readyNV12PixelBuffer` 且不 Release。
- 抖音若改了 delegate 类名（非 IESMMCaptureKit），需改 `tryInstall` 的候选类。
