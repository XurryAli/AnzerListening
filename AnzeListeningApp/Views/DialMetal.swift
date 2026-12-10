import SwiftUI
import UIKit
import Metal
import QuartzCore

// MARK: - 时钟
//
// 动效有两条独立的时钟：
//   · 旋转时钟：只增不减（暂停时把已转过的角度结进 spinBase，恢复时不跳）；
//   · 显示时钟：播放进度的连续外推（AVPlayer 的 currentTime 只有 4Hz，
//     直接拿来驱画面就是"每秒跳 4 次"的锯齿，必须自己外推 + 缓慢校准）。
//
// 它们以前放在 SwiftUI 的 @State 里，每帧写状态 = 每帧触发一次视图更新。
// 现在抽成一个普通对象：渲染循环直接读，改它**不会**触发任何 SwiftUI 更新。

final class DialTimeline {
    /// 外圈角速度（度/秒）。慢一点才像"转"，快了像风扇
    let ringSpeed: Double = 5.5
    /// 圆盘角速度相对外圈的比例
    let diskRatio: Double = 4.0 / 5.5

    private var spinBase: Double = 0
    private var spinDate: CFTimeInterval = CACurrentMediaTime()

    private var clockBase: TimeInterval = 0
    private var clockDate: CFTimeInterval = CACurrentMediaTime()
    private var clockRate: Double = 1

    func angle(at now: CFTimeInterval) -> Double {
        spinBase + max(now - spinDate, 0) * ringSpeed
    }

    func time(at now: CFTimeInterval) -> TimeInterval {
        clockBase + max(now - clockDate, 0) * clockRate
    }

    /// 暂停：把已经转过的角度定格下来
    func freezeSpin(at now: CFTimeInterval) {
        spinBase = angle(at: now)
        spinDate = now
    }

    /// 恢复播放：从定格的角度接着转
    func restartSpin(at now: CFTimeInterval) {
        spinDate = now
    }

    /// 重新锚定显示时钟（跳播 / 切歌 / 恢复播放 / 首次出现）
    func anchorClock(to value: TimeInterval, rate: Double, at now: CFTimeInterval) {
        clockBase = value
        clockDate = now
        clockRate = max(rate, 0.1)
    }

    /// 只改速率、保持画面连续（用于 ±4% 的相位追赶）
    func setRate(_ rate: Double, at now: CFTimeInterval) {
        clockBase = time(at: now)
        clockDate = now
        clockRate = max(rate, 0.1)
    }
}

// MARK: - 送进着色器的频谱
//
// 频谱数据本身只有 21.5 帧/秒（离线 FFT 的 hop 决定的），直接在 60/120Hz 上
// 播放会"一顿一顿"。所以取相邻两帧 A、B 一起送进去，GPU 按 blend 插值，
// 条长的变化在显卡上连续完成 —— 数据还是 21.5Hz，画面却是 120Hz。

struct DialLevels {
    var a: [Float]
    var b: [Float]
    var blend: Float
    var ready: Bool

    static let zero: [Float] = [Float](repeating: 0, count: 32)
    static let empty = DialLevels(a: DialLevels.zero, b: DialLevels.zero, blend: 0, ready: false)
}

extension SpectrumAnalyzer {
    /// 取相邻两帧 + 插值系数：GPU 在这两帧之间连续过渡，
    /// 于是 21.5Hz 的数据也能画出 120Hz 的顺滑变化。
    func dialLevels(at time: TimeInterval) -> DialLevels {
        let frames = self.frames
        guard !frames.isEmpty else { return DialLevels.empty }
        let step = max(frameStep, 0.0001)
        let position = max(time / step, 0)
        let low = min(Int(position), frames.count - 1)
        let high = min(low + 1, frames.count - 1)
        let blend = Float(min(max(position - Double(low), 0), 1))
        return DialLevels(a: frames[low], b: frames[high], blend: blend, ready: true)
    }
}

// MARK: - 着色器
//
// 整块动效（圆盘角向渐变 + 高光 + 两道唱片细纹 + 72 根频谱条）全部在
// 片元着色器里按像素算出来：
//   · 没有视图树、没有布局、没有每帧重栅格化；
//   · 旋转只是 uniform 里的一个角度，显卡顺手就转了；
//   · 条形的圆头端帽用「点到线段距离」算，天然抗锯齿。
//
// 顶点阶段只用一个铺满屏幕的三角形（位置在顶点着色器里算，不需要顶点缓冲）。

private let dialShaderSource = """
#include <metal_stdlib>
using namespace metal;

constant float kPI = 3.14159265358979;

struct VOut {
    float4 position [[position]];
    float2 uv;
};

vertex VOut dial_vertex(uint vid [[vertex_id]]) {
    float2 uv = float2(float((vid << 1) & 2), float(vid & 2));
    VOut out;
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.uv = uv;
    return out;
}

// 32 段频谱按位置线性铺到 72 根条上，并在 A/B 两帧之间插值
static float bandValue(constant float *u, int idx, float blend) {
    float pos = (float(idx) / 72.0) * 31.0;
    int lo = clamp(int(floor(pos)), 0, 30);
    float frac = pos - float(lo);
    float a = mix(u[10 + lo], u[11 + lo], frac);
    float b = mix(u[42 + lo], u[43 + lo], frac);
    return mix(a, b, blend);
}

fragment float4 dial_fragment(VOut v [[stage_in]],
                              constant float *u [[buffer(0)]]) {
    float2 size    = float2(u[0], u[1]);
    float  R       = u[2];
    float2 center  = float2(u[3], u[4]);
    float  sweep   = u[5];
    float  diskAng = u[6];
    float  ready   = u[7];
    float  time    = u[8];
    float  blend   = u[9];
    float3 primary = float3(u[74], u[75], u[76]);
    float3 purple  = float3(u[78], u[79], u[80]);

    // uv 的 y 轴在 Metal 里朝上，这里翻过来，与 SwiftUI 的坐标系一致
    float2 p = float2(v.uv.x, 1.0 - v.uv.y) * size;
    float2 d = p - center;
    float  r = length(d);

    float aa = 1.0;   // 一个像素的抗锯齿带

    float3 col = float3(0.0);
    float  alpha = 0.0;

    // ---------- 圆盘 ----------
    float rd = R * 0.64;
    float diskMask = saturate((rd - r) / aa + 0.5);
    if (diskMask > 0.0) {
        // 角向渐变：主色 → 主色 → 紫 → 主色（与 AngularGradient 的四色均分一致）
        float ang = fract((atan2(d.y, d.x) - diskAng) / (2.0 * kPI));
        float t = ang * 3.0;
        float3 base = t < 1.0 ? primary
                    : (t < 2.0 ? mix(primary, purple, t - 1.0)
                               : mix(purple, primary, t - 2.0));

        // 左上高光（相对圆盘：UnitPoint(0.30, 0.22) 换算成半径比例就是 -0.40 / -0.56）
        float2 hc = center + float2(-0.40, -0.56) * rd;
        float hi = saturate(1.0 - length(p - hc) / rd) * 0.30;
        base = mix(base, float3(1.0), hi);

        // 两道唱片细纹
        float ring1 = rd * 0.80;
        float ring2 = rd * 0.66;
        float line1 = saturate(1.0 - abs(r - ring1) / aa) * 0.13;
        float line2 = saturate(1.0 - abs(r - ring2) / aa) * 0.09;
        base = mix(base, float3(1.0), max(line1, line2));

        col = mix(col, base, diskMask);
        alpha = alpha + diskMask * (1.0 - alpha);
    }

    // ---------- 外圈 72 根条 ----------
    float baseR  = R * 0.655;
    float maxLen = R * 0.295;
    float minLen = R * 0.042;
    float halfW  = max(1.6, R * 0.013) * 0.5;

    if (r > baseR - halfW - aa && r < baseR + maxLen + halfW + aa) {
        float angStep = 2.0 * kPI / 72.0;
        // 第 0 根在正上方，整圈跟着 sweep 转
        float rel = atan2(d.y, d.x) + kPI * 0.5 - sweep;
        int idx = clamp(int(fract(rel / (2.0 * kPI)) * 72.0), 0, 71);
        float bc = (float(idx) + 0.5) * angStep - kPI * 0.5 + sweep;
        float2 dir = float2(cos(bc), sin(bc));

        // 频谱还没算完（开头一两秒）时给一圈轻微起伏的短条，
        // 否则整圈只剩 0.042 的极短刺，看上去像"动效坏了"
        float lvl = ready > 0.5 ? bandValue(u, idx, blend)
                                : (0.13 + 0.09 * sin(time * 2.2 + float(idx) * 0.26));

        float len = minLen + maxLen * lvl;
        float2 a0 = center + dir * baseR;
        float2 a1 = center + dir * (baseR + len);
        float2 pa = p - a0;
        float2 ba = a1 - a0;
        float h = saturate(dot(pa, ba) / max(dot(ba, ba), 0.0001f));
        float dist = length(pa - ba * h);

        // 圆头端帽 = 到线段距离小于半宽
        float barMask = saturate((halfW - dist) / aa + 0.5);
        float barAlpha = barMask * (0.26 + 0.62 * lvl);

        col = mix(col, float3(1.0), barAlpha);
        alpha = alpha + barAlpha * (1.0 - alpha);
    }

    // 预乘 alpha：管线用 .one / .oneMinusSourceAlpha 合成，
    // 这样圆盘之外的透明区域能和播放页的渐变底正确叠加
    return float4(col * alpha, alpha);
}
"""

// MARK: - 管线（进程内只建一次）

enum DialPipeline {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    static let state: MTLRenderPipelineState? = {
        guard let device = DialPipeline.device else { return nil }
        // 运行时编译：工程里不需要额外的 .metal 文件与编译期构建步骤
        guard let library = try? device.makeLibrary(source: dialShaderSource, options: nil),
              let vertex = library.makeFunction(name: "dial_vertex"),
              let fragment = library.makeFunction(name: "dial_fragment") else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment

        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = .bgra8Unorm
        attachment.isBlendingEnabled = true
        attachment.rgbBlendOperation = .add
        attachment.alphaBlendOperation = .add
        attachment.sourceRGBBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha

        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }()

    static var isReady: Bool { state != nil }
}

// MARK: - Metal 视图
//
// 不用 MTKView，直接用「UIView + CAMetalLayer + 自己的 CADisplayLink」：
// 什么时候画、什么时候停完全由我们决定，没有 MTKView 那套 delegate/暂停语义，
// 也不会出现"系统替我接管了绘制"的意外。
//
// 每帧的工作量：算一个角度 → 填 82 个 float 的 uniform → 编一次 draw call。
// **SwiftUI 完全不参与**，主线程不会因为视图求值而掉帧。

final class DialMetalView: UIView {
    var timeline = DialTimeline()
    /// 频谱来源（只在主线程读）
    var analyzer: SpectrumAnalyzer?

    /// true 时开渲染循环；由 SwiftUI 按"是否在播"设置
    var isRunning = false {
        didSet {
            guard isRunning != oldValue else { return }
            if isRunning { startLoop() } else { stopLoop() }
        }
    }

    private let pipeline: MTLRenderPipelineState?
    private let commandQueue: MTLCommandQueue?
    private let primaryTint: SIMD4<Float>
    private let purpleTint: SIMD4<Float>
    private var link: CADisplayLink?

    override class var layerClass: AnyClass { CAMetalLayer.self }

    private var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    init() {
        let device = DialPipeline.device
        pipeline = DialPipeline.state
        commandQueue = device?.makeCommandQueue()
        // 播放页固定深色，所以直接取深色那一套色值
        primaryTint = DialMetalView.components(of: Palette.primary, dark: true)
        purpleTint = DialMetalView.components(of: Palette.purple, dark: true)

        super.init(frame: .zero)

        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        ml_setup(device)

        // 退到后台就别再画：CADisplayLink 在后台会继续被调度，
        // 而这时 drawable 往往拿不到，主线程会耗在等 drawable 上。
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleResignActive),
                           name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(handleBecomeActive),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    deinit {
        NotificationCenter.default.removeObserver(self)
        link?.invalidate()
    }

    @objc private func handleResignActive() { stopLoop() }

    @objc private func handleBecomeActive() {
        if isRunning, window != nil { startLoop() }
    }

    private func ml_setup(_ device: MTLDevice?) {
        guard let ml = metalLayer else { return }
        ml.device = device
        ml.pixelFormat = .bgra8Unorm
        ml.framebufferOnly = true
        ml.isOpaque = false
        // ⚠️ 必须保持 true（默认值）。
        // 上一版写了 false，以为"不等待 drawable"更安全，实际相反：
        // `nextDrawable()` 在拿不到 drawable 时会**一直阻塞**，而这个调用在主线程上。
        // 一旦图层暂时不可呈现（被全屏页盖住、退后台、尺寸为 0），整个 App 直接冻住 ——
        // 表现就是"播放时所有页面卡死、连打字都卡，暂停就好了"。
        // true 表示最多等 1 秒就返回 nil，我们直接跳过这一帧。
        ml.allowsNextDrawableTimeout = true
        ml.presentsWithTransaction = false
        updateDrawableSize()
    }

    private static func components(of color: Color, dark: Bool) -> SIMD4<Float> {
        let style: UIUserInterfaceStyle = dark ? .dark : .light
        let resolved = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        resolved.getRed(&r, green: &g, blue: &b, alpha: &a)
        return SIMD4<Float>(Float(r), Float(g), Float(b), Float(a))
    }

    // MARK: 尺寸与生命周期

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDrawableSize()
        if window == nil { stopLoop() }
        else if isRunning { startLoop() }
    }

    private func updateDrawableSize() {
        guard let ml = metalLayer, bounds.width > 0, bounds.height > 0 else { return }
        let scale = window?.screen.scale ?? contentScaleFactor
        let size = CGSize(width: (bounds.width * max(scale, 1)).rounded(),
                          height: (bounds.height * max(scale, 1)).rounded())
        if ml.drawableSize != size { ml.drawableSize = size }
    }

    // MARK: 渲染循环

    private func startLoop() {
        guard link == nil, window != nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step))
        // 60Hz 就够：频谱数据本身只有 10.7 帧/秒，GPU 还会在相邻帧之间插值。
        // 120Hz 只是让同一个画面多算一遍，白白多吃一倍的 GPU 和内存带宽。
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    private func stopLoop() {
        link?.invalidate()
        link = nil
    }

    @objc private func step(_ link: CADisplayLink) {
        render()
    }

    // MARK: 一帧

    private func render() {
        guard let pipeline = pipeline, let queue = commandQueue, let ml = metalLayer,
              ml.drawableSize.width > 0, ml.drawableSize.height > 0,
              let drawable = ml.nextDrawable(),
              let command = queue.makeCommandBuffer() else { return }

        let now = CACurrentMediaTime()
        let shown = timeline.time(at: now)
        let sweep = timeline.angle(at: now) * .pi / 180
        let levels = analyzer?.dialLevels(at: shown) ?? DialLevels.empty

        var u = [Float](repeating: 0, count: 82)
        let width = Float(ml.drawableSize.width)
        let height = Float(ml.drawableSize.height)
        u[0] = width
        u[1] = height
        u[2] = min(width, height) / 2
        u[3] = width / 2
        u[4] = height / 2
        u[5] = Float(sweep)
        u[6] = Float(sweep * timeline.diskRatio)
        u[7] = levels.ready ? 1 : 0
        u[8] = Float(shown)
        u[9] = levels.blend
        for i in 0..<DialLevels.zero.count {
            u[10 + i] = i < levels.a.count ? levels.a[i] : 0
            u[42 + i] = i < levels.b.count ? levels.b[i] : 0
        }
        u[74] = primaryTint.x; u[75] = primaryTint.y; u[76] = primaryTint.z; u[77] = primaryTint.w
        u[78] = purpleTint.x;  u[79] = purpleTint.y;  u[80] = purpleTint.z;  u[81] = purpleTint.w

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        u.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                encoder.setFragmentBytes(base, length: raw.count, index: 0)
            }
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        encoder.endEncoding()
        command.present(drawable)
        command.commit()
    }
}

// MARK: - SwiftUI 桥

struct DialMetalRepresentable: UIViewRepresentable {
    var timeline: DialTimeline
    var analyzer: SpectrumAnalyzer
    var isPlaying: Bool

    func makeUIView(context: Context) -> DialMetalView {
        let view = DialMetalView()
        view.timeline = timeline
        view.analyzer = analyzer
        view.isRunning = isPlaying
        return view
    }

    func updateUIView(_ view: DialMetalView, context: Context) {
        view.timeline = timeline
        view.analyzer = analyzer
        view.isRunning = isPlaying
    }
}
