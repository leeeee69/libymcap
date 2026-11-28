// libymcap.m — 一米(YiMi/VCam) 在抖音(IESSMMCaptureKit)下的“取帧-替换”外挂
// 目标：宿主 delegate 交付的 CMSampleBuffer 没有 imageBuffer（cam=0x0），
//       本库在宿主 delegate 方法最外层包一层：用一米自己的最新帧重建 CMSampleBuffer 再往下传。
// 依赖：一米 dylib 已加载（VCamManager.shared.pipeline）。无需 substrate。
// 编译：见 .github/workflows/build.yml（macOS + iphoneos SDK, arm64）

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

static IMP   gOrigImp = NULL;
static Class gHostCls = Nil;
static int   gInstalled = 0;

static id vcamPipeline(void) {
    Class M = objc_getClass("VCamManager");
    if (!M) return nil;
    id mgr = ((id (*)(id, SEL))objc_msgSend)((id)M, sel_registerName("shared"));
    if (!mgr) return nil;
    if (![mgr respondsToSelector:sel_registerName("pipeline")]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(mgr, sel_registerName("pipeline"));
}

// 取一米当前 ready 帧（名字带 copy → 返回 +1，需 CFRelease）
static CVPixelBufferRef vcamLatestFrame(void) {
    id p = vcamPipeline();
    if (!p) return NULL;
    if ([p respondsToSelector:sel_registerName("copyReadyNV12ForCamera")])
        return ((CVPixelBufferRef (*)(id, SEL))objc_msgSend)(p, sel_registerName("copyReadyNV12ForCamera"));
    if ([p respondsToSelector:sel_registerName("readyNV12PixelBuffer")])
        return ((CVPixelBufferRef (*)(id, SEL))objc_msgSend)(p, sel_registerName("readyNV12PixelBuffer"));
    return NULL;
}

static void myCaptureOutput(id self, SEL _cmd, id output, CMSampleBufferRef sbuf, id conn) {
    typedef void (*OrigFn)(id, SEL, id, CMSampleBufferRef, id);
    OrigFn orig = (OrigFn)gOrigImp;
    if (!orig) return;

    if (!sbuf) { orig(self, _cmd, output, sbuf, conn); return; }

    CVPixelBufferRef frame = vcamLatestFrame();
    if (!frame) { orig(self, _cmd, output, sbuf, conn); return; }

    CMFormatDescriptionRef fd = CMSampleBufferGetFormatDescription(sbuf);
    if (!fd) { CFRelease(frame); orig(self, _cmd, output, sbuf, conn); return; }

    CMSampleTimingInfo timing;
    memset(&timing, 0, sizeof(timing));
    if (CMSampleBufferGetSampleTimingInfo(sbuf, 0, &timing) != noErr) {
        timing.duration = kCMTimeInvalid;
        timing.presentationTimeStamp = CMSampleBufferGetPresentationTimeStamp(sbuf);
        timing.decodeTimeStamp = kCMTimeInvalid;
    }

    CMSampleBufferRef out = NULL;
    OSStatus st = CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, frame, fd, &timing, &out);
    if (st == noErr && out) {
        orig(self, _cmd, output, out, conn);
        CFRelease(out);
    } else {
        orig(self, _cmd, output, sbuf, conn);
    }
    CFRelease(frame);
}

static void tryInstall(void) {
    if (gInstalled) return;
    Class c = NSClassFromString(@"IESMMCaptureKit");
    if (!c) c = NSClassFromString(@"AVCaptureVideoDataOutput");
    if (!c) return;
    SEL s = sel_registerName("captureOutput:didOutputSampleBuffer:fromConnection:");
    Method m = class_getInstanceMethod(c, s);
    if (!m) return;
    IMP cur = method_getImplementation(m);
    if (cur == (IMP)myCaptureOutput) { gInstalled = 1; return; }
    gOrigImp = cur;          // 链在最外层：先跑一米自己的 swizzle
    gHostCls = c;
    method_setImplementation(m, (IMP)myCaptureOutput);
    gInstalled = 1;
    NSLog(@"[libymcap] installed on %@ (orig=%p)", NSStringFromClass(c), gOrigImp);
}

__attribute__((constructor))
static void libymcap_init(void) {
    NSLog(@"[libymcap] loaded, pid=%d", getpid());
    for (int i = 1; i <= 12; i++) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ tryInstall(); });
    }
}
