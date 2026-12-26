import Foundation
import GokeCore
import GokeShared
import SwiftUI
#if canImport(UIKit)
    import UIKit
#endif

// MARK: - SliderCaptchaSheet
//
// 教务统一认证（CAS）滑块拼图验证码。
//
// 渲染与上报口径必须与官方脚本（longbow.slidercaptcha.js）完全一致，否则服务端校验不过：
// - 画布 1pt = 1 画布单位；背景铺满 `(canvasLength - 2) x canvasHeight`，左上角对齐；
// - 拼图块宽 = `round(原始宽 * canvasLength / 背景原始宽) - 2`，高 = 画布高，横向随拖动位移；
// - 拖动位移夹在 `[0, canvasLength - 40]`；松手上报 `canvasLength` / `moveLength`（画布逻辑像素取整）与轨迹采样数组。
//
// 视图按 `canvasLength x canvasHeight` 的逻辑尺寸布局，再整体缩放适配可用宽度；
// 上报的 `moveLength` 与轨迹 `dx` / `dy` 一律换算回**画布逻辑像素**。

/// 滑块验证码抽屉内容：由调用方在 `.sheet` 中呈现。
///
/// - Parameters:
///   - challenge: 初始挑战（背景图 + 拼图块 + 画布尺寸）。
///   - onVerify: 提交 `canvasLength` / `moveLength`（画布逻辑像素）与轨迹；返回是否通过。
///   - onReload: 换一张新挑战；返回 nil 表示服务端未给出挑战（此时展示错误并允许重试/取消）。
///   - onSolved: 校验通过（只调用一次）。
///   - onCancel: 用户放弃（只调用一次，任何状态下都可用，保证不存在无放弃路径的死锁）。
public struct SliderCaptchaSheet: View {
    // MARK: Metrics

    private enum Metrics {
        /// 滑块手柄宽度（画布单位）：拖动上限 = 画布长 - 手柄宽，与官方脚本一致。
        static let handleWidth: CGFloat = 40
        /// 滑轨高度（pt）。
        static let trackHeight: CGFloat = 44
        /// 画布放大上限，避免大屏上把验证码图放得过大。
        static let maxScale: CGFloat = 1.5
        /// 轨迹采样最小间隔（毫秒），照抄官方脚本。
        static let sampleIntervalMs: Int64 = 20
        /// 轨迹采样最小位移（画布单位），照抄官方脚本。
        static let sampleMinStep: CGFloat = 2
        /// 加载态占位高度，与模型默认画布高一致。
        static let placeholderHeight: CGFloat = 155
    }

    private static let hint = "向右拖动滑块，把拼图移到缺口位置"
    private static let verifyingText = "验证中…"
    private static let loadingText = "正在加载验证码…"
    private static let failedText = "没对准，请再试一次"
    private static let reloadFailedText = "验证码加载失败，请重试"

    // MARK: Inputs

    private let onVerify: (Int, Int, [JxfwSliderTrack]) async throws -> Bool
    private let onReload: () async throws -> JxfwSliderChallenge?
    private let onSolved: () -> Void
    private let onCancel: () -> Void

    // MARK: State

    /// 当前挑战；换图（`onReload`）后整体替换，位移与轨迹一并归零。
    @State private var challenge: JxfwSliderChallenge?
    @State private var images: SliderCaptchaImages?
    @State private var availableWidth: CGFloat = 0

    @State private var isVerifying: Bool = false
    @State private var isReloading: Bool = false
    @State private var errorMessage: String?
    /// 已给出终态（`onSolved` / `onCancel`），用于忽略迟到的网络结果。
    @State private var hasEnded: Bool = false

    /// 当前拖动位移（画布单位，1pt = 1 画布单位）。
    @State private var dragOffset: CGFloat = 0
    /// 累计纵向位移（画布单位），只用于轨迹上报。
    @State private var cumulativeY: CGFloat = 0
    @State private var isDragging: Bool = false
    @State private var samples: [JxfwSliderTrack] = []
    @State private var lastSampleAt: Int64 = 0
    @State private var lastSampleX: CGFloat = 0

    @Environment(\.gokeTheme) private var theme

    // MARK: Init

    public init(
        challenge: JxfwSliderChallenge,
        onVerify: @escaping (_ canvasLength: Int, _ moveLength: Int, _ tracks: [JxfwSliderTrack]) async throws -> Bool,
        onReload: @escaping () async throws -> JxfwSliderChallenge?,
        onSolved: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        _challenge = State(initialValue: challenge)
        self.onVerify = onVerify
        self.onReload = onReload
        self.onSolved = onSolved
        self.onCancel = onCancel
    }

    // MARK: Body

    public var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: GokeSpacing.md) {
                if let challenge, let images {
                    canvasView(challenge, images: images)
                    trackView(challenge)
                    hintRow
                } else {
                    placeholder
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(GokeTypography.footnote)
                        .foregroundStyle(theme.removed)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, GokeSpacing.xl)
            .padding(.top, GokeSpacing.sm)
            .padding(.bottom, GokeSpacing.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { availableWidth = proxy.size.width }
                        .onChange(of: proxy.size.width) { _, width in availableWidth = width }
                }
            }
            .navigationTitle("安全验证")
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { cancel() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("换一张") {
                        Task { await reload(keepError: false) }
                    }
                    .disabled(isVerifying || isReloading)
                }
            }
        }
        .tint(theme.accent)
        .task(id: challenge) {
            let decoded = challenge.flatMap(Self.decodeImages)
            images = decoded
            if challenge != nil, decoded == nil {
                errorMessage = "验证码图片解析失败，请点「换一张」重试"
            }
        }
    }

    // MARK: Subviews

    private var hintRow: some View {
        HStack(spacing: GokeSpacing.sm) {
            if isVerifying {
                ProgressView()
                    .controlSize(.small)
            }
            Text(isVerifying ? Self.verifyingText : Self.hint)
                .font(GokeTypography.footnote)
                .foregroundStyle(theme.muted)
        }
    }

    private var placeholder: some View {
        VStack(spacing: GokeSpacing.md) {
            if isReloading {
                ProgressView()
                Text(Self.loadingText)
                    .font(GokeTypography.footnote)
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Metrics.placeholderHeight)
    }

    /// 画布：按逻辑尺寸布局后整体缩放，缩放锚点在左上角（与官方脚本的左上对齐一致）。
    private func canvasView(_ challenge: JxfwSliderChallenge, images: SliderCaptchaImages) -> some View {
        let length = CGFloat(max(1, challenge.canvasLength))
        let height = CGFloat(max(1, challenge.canvasHeight))
        let factor = scale(for: challenge)
        return ZStack(alignment: .topLeading) {
            Image(uiImage: images.background)
                .resizable()
                .frame(width: max(0, length - 2), height: height)
            Image(uiImage: images.piece)
                .resizable()
                .frame(width: CGFloat(images.pieceWidth), height: height)
                .offset(x: dragOffset)
        }
        .frame(width: length, height: height, alignment: .topLeading)
        .clipped()
        .scaleEffect(factor, anchor: .topLeading)
        .frame(width: length * factor, height: height * factor, alignment: .topLeading)
    }

    private func trackView(_ challenge: JxfwSliderChallenge) -> some View {
        let length = CGFloat(max(1, challenge.canvasLength))
        let factor = scale(for: challenge)
        let handleWidth = Metrics.handleWidth * factor
        let maxTravel = max(0, length - Metrics.handleWidth)
        return ZStack(alignment: .leading) {
            Capsule()
                .fill(theme.surfaceHighest)
            Rectangle()
                .fill(theme.accentContainer)
                .frame(width: max(0, dragOffset * factor))
            Image(systemName: "chevron.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(theme.onAccent)
                .frame(width: handleWidth, height: Metrics.trackHeight)
                .background(theme.accent)
                .clipShape(Capsule())
                .offset(x: dragOffset * factor)
                .gesture(dragGesture(length: length, factor: factor, maxTravel: maxTravel))
                .accessibilityLabel(Self.hint)
        }
        .frame(width: length * factor, height: Metrics.trackHeight)
        .clipShape(Capsule())
    }

    // MARK: Geometry

    /// 画布缩放系数：逻辑画布像素 → 屏幕 pt。
    private func scale(for challenge: JxfwSliderChallenge) -> CGFloat {
        let length = CGFloat(max(1, challenge.canvasLength))
        guard availableWidth > 0 else { return 1 }
        return min(availableWidth, length * Metrics.maxScale) / length
    }

    // MARK: Drag & Track Sampling

    private func dragGesture(length: CGFloat, factor: CGFloat, maxTravel: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard !isVerifying, !hasEnded else { return }
                if !isDragging {
                    isDragging = true
                    beginRecording()
                    // 触觉只用于拖动与提交，普通点击（换一张 / 取消）不振动。
                    GokeHaptics.prepareDragSession()
                    GokeHaptics.longPressStarted()
                }
                let next = min(max(value.translation.width / factor, 0), maxTravel)
                dragOffset = next
                cumulativeY = value.translation.height / factor
                recordMove(x: next, y: cumulativeY)
            }
            .onEnded { _ in
                guard isDragging, !hasEnded else { return }
                finishDrag(length: Int(length.rounded()))
            }
    }

    /// 一次拖动开始：重置采样并写入原点采样 `(0, 0, 0)`。
    private func beginRecording() {
        samples = [JxfwSliderTrack(dx: 0, dy: 0, dt: 0)]
        lastSampleAt = Self.nowMs()
        lastSampleX = 0
    }

    /// 拖动过程中的采样点：距上次采样 ≥ 20ms 且位移 ≥ 2（画布单位）才追加。
    private func recordMove(x: CGFloat, y: CGFloat) {
        let now = Self.nowMs()
        let dt = now - lastSampleAt
        guard dt >= Metrics.sampleIntervalMs else { return }
        guard abs(x - lastSampleX) >= Metrics.sampleMinStep else { return }
        samples.append(JxfwSliderTrack(dx: Int(x.rounded()), dy: Int(y.rounded()), dt: Int(dt)))
        lastSampleAt = now
        lastSampleX = x
    }

    /// 松手：总是追加最终采样，复位拖动后提交校验。
    private func finishDrag(length: Int) {
        let finalOffset = dragOffset
        let finalY = cumulativeY
        var tracks = samples
        tracks.append(
            JxfwSliderTrack(
                dx: Int(finalOffset.rounded()),
                dy: Int(finalY.rounded()),
                dt: Int(max(0, Self.nowMs() - lastSampleAt))
            )
        )
        resetDragState()
        GokeHaptics.swipeCommit()
        let moveLength = Int(finalOffset.rounded())
        Task { await verify(canvasLength: length, moveLength: moveLength, tracks: tracks) }
    }

    private func resetDragState() {
        dragOffset = 0
        cumulativeY = 0
        isDragging = false
        samples = []
        lastSampleAt = 0
        lastSampleX = 0
    }

    // MARK: Verification

    private func verify(canvasLength: Int, moveLength: Int, tracks: [JxfwSliderTrack]) async {
        guard !isVerifying, !hasEnded else { return }
        isVerifying = true
        defer { isVerifying = false }
        do {
            let passed = try await onVerify(canvasLength, moveLength, tracks)
            guard !hasEnded else { return }
            if passed {
                hasEnded = true
                onSolved()
            } else {
                // 一次挑战只能校验一次，换一张新图再试。
                errorMessage = Self.failedText
                await reload(keepError: true)
            }
        } catch {
            guard !hasEnded else { return }
            errorMessage = CampusHelpers.jxfwErrorMessage(error)
            await reload(keepError: true)
        }
    }

    /// 换一张新挑战；`keepError` 为真时保留上一次校验失败的提示。
    private func reload(keepError: Bool) async {
        guard !hasEnded, !isReloading else { return }
        isReloading = true
        defer { isReloading = false }
        if !keepError { errorMessage = nil }
        resetDragState()
        do {
            if let next = try await onReload() {
                challenge = next
            } else {
                challenge = nil
                errorMessage = errorMessage ?? Self.reloadFailedText
            }
        } catch {
            challenge = nil
            errorMessage = CampusHelpers.jxfwErrorMessage(error)
        }
    }

    private func cancel() {
        guard !hasEnded else { return }
        hasEnded = true
        onCancel()
    }

    // MARK: Helpers

    /// 单调时钟毫秒数（避免系统时间跳变影响 `dt`）。
    private static func nowMs() -> Int64 {
        Int64(ProcessInfo.processInfo.systemUptime * 1000)
    }

    /// 解码背景图与拼图块，并按官方口径算出拼图块绘制宽度；失败返回 nil。
    private static func decodeImages(_ challenge: JxfwSliderChallenge) -> SliderCaptchaImages? {
        guard !challenge.background.isEmpty, !challenge.piece.isEmpty else { return nil }
        guard let background = UIImage(data: challenge.background),
            let piece = UIImage(data: challenge.piece)
        else { return nil }
        let backgroundWidth = background.cgImage?.width ?? Int(background.size.width * background.scale)
        let pieceOriginalWidth = piece.cgImage?.width ?? Int(piece.size.width * piece.scale)
        let pieceWidth: Int
        if backgroundWidth > 0, pieceOriginalWidth > 0 {
            pieceWidth =
                Int((Double(pieceOriginalWidth) * Double(challenge.canvasLength) / Double(backgroundWidth)).rounded())
                - 2
        } else {
            pieceWidth = challenge.canvasLength / 4
        }
        return SliderCaptchaImages(
            background: background,
            piece: piece,
            pieceWidth: max(1, pieceWidth)
        )
    }
}

// MARK: - Campus Login Captcha Sheet Modifier

private struct CampusLoginCaptchaSheetModifier<Continuation>: ViewModifier {
    @Binding var isPresented: Bool
    let alsoDismiss: Binding<Bool>?
    @Binding var challenge: JxfwSliderChallenge?
    let continuation: Binding<Continuation?>?
    let client: any CampusLoginCaptchaClient
    let resolveUsername: (Continuation?) -> String
    let onSolved: (Continuation?) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                if let activeChallenge = challenge {
                    if let continuation {
                        if let activeContinuation = continuation.wrappedValue {
                            sheetContent(challenge: activeChallenge, activeContinuation: activeContinuation)
                                .gokeSheet(detents: [.medium, .large])
                        }
                    } else {
                        sheetContent(challenge: activeChallenge, activeContinuation: nil)
                            .gokeSheet(detents: [.medium, .large])
                    }
                }
            }
    }

    @MainActor
    private func sheetContent(
        challenge activeChallenge: JxfwSliderChallenge,
        activeContinuation: Continuation?
    ) -> some View {
        let client = self.client
        let loginUser = resolveUsername(activeContinuation)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SliderCaptchaSheet(
            challenge: activeChallenge,
            onVerify: { canvasLength, moveLength, tracks in
                try await client.verifyLoginCaptcha(
                    canvasLength: canvasLength,
                    moveLength: moveLength,
                    tracks: tracks
                )
            },
            onReload: { try await client.prepareLoginCaptcha(username: loginUser) },
            onSolved: {
                let pending = clearCaptchaState()
                onSolved(pending)
            },
            onCancel: {
                _ = clearCaptchaState()
            }
        )
    }

    @MainActor
    private func clearCaptchaState() -> Continuation? {
        isPresented = false
        alsoDismiss?.wrappedValue = false
        challenge = nil
        let pending = continuation?.wrappedValue
        continuation?.wrappedValue = nil
        return pending
    }
}

public extension View {
    /// 呈现校园登录滑块验证码抽屉，并在通过或取消时统一清理展示与挑战状态。
    func campusLoginCaptchaSheet(
        isPresented: Binding<Bool>,
        alsoDismiss: Binding<Bool>? = nil,
        challenge: Binding<JxfwSliderChallenge?>,
        client: any CampusLoginCaptchaClient,
        username: String,
        onSolved: @escaping () -> Void
    ) -> some View {
        modifier(
            CampusLoginCaptchaSheetModifier<Never>(
                isPresented: isPresented,
                alsoDismiss: alsoDismiss,
                challenge: challenge,
                continuation: nil,
                client: client,
                resolveUsername: { _ in username },
                onSolved: { _ in onSolved() }
            )
        )
    }

    /// 呈现带续传状态的校园登录滑块验证码抽屉，并在通过或取消时统一清理展示、挑战与续传状态。
    func campusLoginCaptchaSheet<Continuation>(
        isPresented: Binding<Bool>,
        alsoDismiss: Binding<Bool>? = nil,
        challenge: Binding<JxfwSliderChallenge?>,
        continuation: Binding<Continuation?>,
        client: any CampusLoginCaptchaClient,
        username: @escaping (Continuation) -> String,
        onSolved: @escaping (Continuation) -> Void
    ) -> some View {
        modifier(
            CampusLoginCaptchaSheetModifier(
                isPresented: isPresented,
                alsoDismiss: alsoDismiss,
                challenge: challenge,
                continuation: continuation,
                client: client,
                resolveUsername: { pending in
                    pending.map(username) ?? ""
                },
                onSolved: { pending in
                    guard let pending else { return }
                    onSolved(pending)
                }
            )
        )
    }

    /// 呈现带续传状态的校园登录滑块验证码抽屉（使用固定账号字符串重拉挑战）。
    func campusLoginCaptchaSheet<Continuation>(
        isPresented: Binding<Bool>,
        alsoDismiss: Binding<Bool>? = nil,
        challenge: Binding<JxfwSliderChallenge?>,
        continuation: Binding<Continuation?>,
        client: any CampusLoginCaptchaClient,
        username: String,
        onSolved: @escaping (Continuation) -> Void
    ) -> some View {
        campusLoginCaptchaSheet(
            isPresented: isPresented,
            alsoDismiss: alsoDismiss,
            challenge: challenge,
            continuation: continuation,
            client: client,
            username: { _ in username },
            onSolved: onSolved
        )
    }
}

// MARK: - Decoded Images

/// 解码后的验证码图片与按官方口径换算出的拼图块绘制宽度。
private struct SliderCaptchaImages {
    let background: UIImage
    let piece: UIImage
    /// 拼图块绘制宽度 = `round(原始宽 * canvasLength / 背景原始宽) - 2`。
    let pieceWidth: Int
}
