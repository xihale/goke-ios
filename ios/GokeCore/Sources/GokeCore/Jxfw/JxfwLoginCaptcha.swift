import Foundation

// MARK: - 统一认证滑块拼图验证码（matches `core/jxfw/JxfwLoginCaptcha.kt`）

/// 统一认证滑块拼图验证码挑战（`common/openSliderCaptcha.htl`）。
///
/// `background` 是带缺口的背景图（JPEG），`piece` 是待拖动的拼图块（透明底 PNG）。
/// `canvasLength` / `canvasHeight` 是官方脚本（longbow.slidercaptcha.js）的画布尺寸，
/// 宿主必须按同一口径渲染，拖动位移才能与服务端校验一致：
/// - 背景图铺满 `(canvasLength - 2) x canvasHeight`，左上角对齐；
/// - 拼图块绘制宽度 = `round(拼图块原始宽度 * canvasLength / 背景图原始宽度) - 2`，高度 = `canvasHeight`，
///   横向偏移即用户拖动距离（单位与 `canvasLength` 一致）。
public struct JxfwSliderChallenge: Sendable, Hashable {
    public var background: Data
    public var piece: Data
    public var canvasLength: Int = 280
    public var canvasHeight: Int = 155

    public init(
        background: Data,
        piece: Data,
        canvasLength: Int = 280,
        canvasHeight: Int = 155
    ) {
        self.background = background
        self.piece = piece
        self.canvasLength = canvasLength
        self.canvasHeight = canvasHeight
    }
}

/// 滑块拖动轨迹的一次采样，字段口径与官方脚本一致：
/// `dx` 水平累计位移、`dy` 纵向位移、`dt` 距上一次采样的毫秒数（单位均为画布像素）。
public struct JxfwSliderTrack: Sendable, Hashable {
    public var dx: Int
    public var dy: Int
    public var dt: Int

    public init(dx: Int, dy: Int, dt: Int) {
        self.dx = dx
        self.dy = dy
        self.dt = dt
    }
}
