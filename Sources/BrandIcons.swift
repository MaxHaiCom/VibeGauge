import SwiftUI
import Darwin

// MARK: - 零依赖 W3C SVG Path 解析器（完整支持 M/m L/l H/h V/v C/c S/s Q/q T/t A/a Z/z）

public enum VGSVGPath {
    public static func parse(_ d: String) -> Path {
        var parser = SVGPathParser(bytes: Array(d.utf8))
        return parser.run()
    }

    private struct SVGPathParser {
        let bytes: [UInt8]
        var idx: Int = 0

        mutating func skipSeparators() {
            while idx < bytes.count {
                let b = bytes[idx]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x2C {
                    idx += 1
                } else {
                    break
                }
            }
        }

        mutating func isNextNumberStart() -> Bool {
            skipSeparators()
            guard idx < bytes.count else { return false }
            let b = bytes[idx]
            return (b >= 0x30 && b <= 0x39) || b == 0x2B || b == 0x2D || b == 0x2E
        }

        mutating func readNumber() -> Double? {
            skipSeparators()
            guard idx < bytes.count else { return nil }
            let start = idx
            if bytes[idx] == 0x2B || bytes[idx] == 0x2D {
                idx += 1
            }
            var hasDigits = false
            while idx < bytes.count, bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
                hasDigits = true
                idx += 1
            }
            if idx < bytes.count, bytes[idx] == 0x2E {
                idx += 1
                while idx < bytes.count, bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
                    hasDigits = true
                    idx += 1
                }
            }
            guard hasDigits else {
                idx = start
                return nil
            }
            if idx < bytes.count, bytes[idx] == 0x65 || bytes[idx] == 0x45 {
                let expStart = idx
                idx += 1
                if idx < bytes.count, bytes[idx] == 0x2B || bytes[idx] == 0x2D {
                    idx += 1
                }
                var expDigits = false
                while idx < bytes.count, bytes[idx] >= 0x30 && bytes[idx] <= 0x39 {
                    expDigits = true
                    idx += 1
                }
                if !expDigits {
                    idx = expStart
                }
            }
            guard let str = String(bytes: bytes[start..<idx], encoding: .ascii) else { return nil }
            return Double(str)
        }

        /// SVG 弧命令第 4/5 参数为单字符布尔标志（SVGO 常压缩为 01-4.45、110、000）。
        mutating func readFlag() -> Bool? {
            skipSeparators()
            guard idx < bytes.count else { return nil }
            let b = bytes[idx]
            if b == 0x30 { idx += 1; return false }
            if b == 0x31 { idx += 1; return true }
            return nil
        }

        mutating func run() -> Path {
            var path = Path()
            var current = CGPoint.zero
            var subpathStart = CGPoint.zero
            var lastCubicCtrl: CGPoint? = nil
            var lastQuadCtrl: CGPoint? = nil
            var cmd: UInt8 = 0

            while true {
                skipSeparators()
                guard idx < bytes.count else { break }
                let b = bytes[idx]
                if (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) {
                    cmd = b
                    idx += 1
                } else if cmd == 0 {
                    break
                }

                switch cmd {
                case 0x4D, 0x6D: // M, m
                    let rel = (cmd == 0x6D)
                    var first = true
                    while let x = readNumber(), let y = readNumber() {
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        if first {
                            path.move(to: pt)
                            subpathStart = pt
                            first = false
                            cmd = rel ? 0x6C : 0x4C
                        } else {
                            path.addLine(to: pt)
                        }
                        current = pt
                        lastCubicCtrl = nil
                        lastQuadCtrl = nil
                    }

                case 0x4C, 0x6C: // L, l
                    let rel = (cmd == 0x6C)
                    while let x = readNumber(), let y = readNumber() {
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        path.addLine(to: pt)
                        current = pt
                        lastCubicCtrl = nil
                        lastQuadCtrl = nil
                    }

                case 0x48, 0x68: // H, h
                    let rel = (cmd == 0x68)
                    while let x = readNumber() {
                        let pt = CGPoint(x: rel ? current.x + x : x, y: current.y)
                        path.addLine(to: pt)
                        current = pt
                        lastCubicCtrl = nil
                        lastQuadCtrl = nil
                    }

                case 0x56, 0x76: // V, v
                    let rel = (cmd == 0x76)
                    while let y = readNumber() {
                        let pt = CGPoint(x: current.x, y: rel ? current.y + y : y)
                        path.addLine(to: pt)
                        current = pt
                        lastCubicCtrl = nil
                        lastQuadCtrl = nil
                    }

                case 0x43, 0x63: // C, c
                    let rel = (cmd == 0x63)
                    while let x1 = readNumber(), let y1 = readNumber(),
                          let x2 = readNumber(), let y2 = readNumber(),
                          let x = readNumber(), let y = readNumber() {
                        let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                        let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        path.addCurve(to: pt, control1: c1, control2: c2)
                        lastCubicCtrl = c2
                        lastQuadCtrl = nil
                        current = pt
                    }

                case 0x53, 0x73: // S, s
                    let rel = (cmd == 0x73)
                    while let x2 = readNumber(), let y2 = readNumber(),
                          let x = readNumber(), let y = readNumber() {
                        let c1: CGPoint
                        if let prev = lastCubicCtrl {
                            c1 = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                        } else {
                            c1 = current
                        }
                        let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        path.addCurve(to: pt, control1: c1, control2: c2)
                        lastCubicCtrl = c2
                        lastQuadCtrl = nil
                        current = pt
                    }

                case 0x51, 0x71: // Q, q
                    let rel = (cmd == 0x71)
                    while let x1 = readNumber(), let y1 = readNumber(),
                          let x = readNumber(), let y = readNumber() {
                        let c = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        path.addQuadCurve(to: pt, control: c)
                        lastQuadCtrl = c
                        lastCubicCtrl = nil
                        current = pt
                    }

                case 0x54, 0x74: // T, t
                    let rel = (cmd == 0x74)
                    while let x = readNumber(), let y = readNumber() {
                        let c: CGPoint
                        if let prev = lastQuadCtrl {
                            c = CGPoint(x: 2 * current.x - prev.x, y: 2 * current.y - prev.y)
                        } else {
                            c = current
                        }
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        path.addQuadCurve(to: pt, control: c)
                        lastQuadCtrl = c
                        lastCubicCtrl = nil
                        current = pt
                    }

                case 0x41, 0x61: // A, a
                    let rel = (cmd == 0x61)
                    while let rx = readNumber(), let ry = readNumber(),
                          let xRotDeg = readNumber(),
                          let largeArc = readFlag(), let sweep = readFlag(),
                          let x = readNumber(), let y = readNumber() {
                        let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                        appendArc(to: &path, from: current, to: pt, rx: rx, ry: ry, xAxisRotationDeg: xRotDeg, largeArc: largeArc, sweep: sweep)
                        current = pt
                        lastCubicCtrl = nil
                        lastQuadCtrl = nil
                    }

                case 0x5A, 0x7A: // Z, z
                    path.closeSubpath()
                    current = subpathStart
                    lastCubicCtrl = nil
                    lastQuadCtrl = nil
                    cmd = 0

                default:
                    cmd = 0
                }

                if !isNextNumberStart() {
                    continue
                }
            }
            return path
        }
    }

    /// W3C SVG 1.1 Appendix F.6.5–F.6.6：端点参数化椭圆弧转三阶贝塞尔曲线段。
    private static func appendArc(
        to path: inout Path,
        from p1: CGPoint,
        to p2: CGPoint,
        rx rawRx: Double,
        ry rawRy: Double,
        xAxisRotationDeg: Double,
        largeArc: Bool,
        sweep: Bool
    ) {
        let x1 = Double(p1.x), y1 = Double(p1.y)
        let x2 = Double(p2.x), y2 = Double(p2.y)
        if x1 == x2 && y1 == y2 { return }

        var rx = abs(rawRx)
        var ry = abs(rawRy)
        if rx == 0 || ry == 0 {
            path.addLine(to: p2)
            return
        }

        let phi = xAxisRotationDeg * .pi / 180.0
        let cosPhi = Darwin.cos(phi)
        let sinPhi = Darwin.sin(phi)

        let dx2 = (x1 - x2) / 2.0
        let dy2 = (y1 - y2) / 2.0
        let x1p = cosPhi * dx2 + sinPhi * dy2
        let y1p = -sinPhi * dx2 + cosPhi * dy2

        // 半径放大修正，保证圆心存在
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1.0 {
            let s = Darwin.sqrt(lambda)
            rx *= s
            ry *= s
        }

        let rxSq = rx * rx
        let rySq = ry * ry
        let x1pSq = x1p * x1p
        let y1pSq = y1p * y1p
        let num = max(0.0, rxSq * rySq - rxSq * y1pSq - rySq * x1pSq)
        let den = rxSq * y1pSq + rySq * x1pSq
        let coefSign: Double = (largeArc == sweep) ? -1.0 : 1.0
        let coef = den > 0 ? coefSign * Darwin.sqrt(num / den) : 0.0

        let cxp = coef * (rx * y1p / ry)
        let cyp = coef * (-ry * x1p / rx)

        let cx = cosPhi * cxp - sinPhi * cyp + (x1 + x2) / 2.0
        let cy = sinPhi * cxp + cosPhi * cyp + (y1 + y2) / 2.0

        func angleBetween(_ ux: Double, _ uy: Double, _ vx: Double, _ vy: Double) -> Double {
            let dot = ux * vx + uy * vy
            let len = Darwin.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy))
            if len == 0 { return 0 }
            let clamped = max(-1.0, min(1.0, dot / len))
            let a = Darwin.acos(clamped)
            return (ux * vy - uy * vx) < 0 ? -a : a
        }

        let ux = (x1p - cxp) / rx
        let uy = (y1p - cyp) / ry
        let vx = (-x1p - cxp) / rx
        let vy = (-y1p - cyp) / ry

        let theta1 = angleBetween(1, 0, ux, uy)
        var dTheta = angleBetween(ux, uy, vx, vy)
        if !sweep && dTheta > 0 {
            dTheta -= 2.0 * .pi
        } else if sweep && dTheta < 0 {
            dTheta += 2.0 * .pi
        }

        let segments = max(1, Int(Darwin.ceil(abs(dTheta) / (.pi / 2.0))))
        let delta = dTheta / Double(segments)
        let alpha = (4.0 / 3.0) * Darwin.tan(delta / 4.0)

        var angle = theta1
        for i in 0..<segments {
            let nextAngle = (i == segments - 1) ? (theta1 + dTheta) : (angle + delta)
            let cos1 = Darwin.cos(angle), sin1 = Darwin.sin(angle)
            let cos2 = Darwin.cos(nextAngle), sin2 = Darwin.sin(nextAngle)

            let e1x = rx * cos1, e1y = ry * sin1
            let e2x = rx * cos2, e2y = ry * sin2

            let d1x = -rx * sin1, d1y = ry * cos1
            let d2x = -rx * sin2, d2y = ry * cos2

            let c1xp = e1x + alpha * d1x
            let c1yp = e1y + alpha * d1y
            let c2xp = e2x - alpha * d2x
            let c2yp = e2y - alpha * d2y

            let c1 = CGPoint(x: cosPhi * c1xp - sinPhi * c1yp + cx, y: sinPhi * c1xp + cosPhi * c1yp + cy)
            let c2 = CGPoint(x: cosPhi * c2xp - sinPhi * c2yp + cx, y: sinPhi * c2xp + cosPhi * c2yp + cy)
            let endPt: CGPoint = (i == segments - 1)
                ? p2
                : CGPoint(x: cosPhi * e2x - sinPhi * e2y + cx, y: sinPhi * e2x + cosPhi * e2y + cy)

            path.addCurve(to: endPt, control1: c1, control2: c2)
            angle = nextAngle
        }
    }
}

// MARK: - @lobehub/icons-static-svg 正版官方 24×24 矢量路径（静态预解析缓存）

private enum VGOfficialBrandPaths {
    enum Raw {
        static let claude = "M4.709 15.955l4.72-2.647.08-.23-.08-.128H9.2l-.79-.048-2.698-.073-2.339-.097-2.266-.122-.571-.121L0 11.784l.055-.352.48-.321.686.06 1.52.103 2.278.158 1.652.097 2.449.255h.389l.055-.157-.134-.098-.103-.097-2.358-1.596-2.552-1.688-1.336-.972-.724-.491-.364-.462-.158-1.008.656-.722.881.06.225.061.893.686 1.908 1.476 2.491 1.833.365.304.145-.103.019-.073-.164-.274-1.355-2.446-1.446-2.49-.644-1.032-.17-.619a2.97 2.97 0 01-.104-.729L6.283.134 6.696 0l.996.134.42.364.62 1.414 1.002 2.229 1.555 3.03.456.898.243.832.091.255h.158V9.01l.128-1.706.237-2.095.23-2.695.08-.76.376-.91.747-.492.584.28.48.685-.067.444-.286 1.851-.559 2.903-.364 1.942h.212l.243-.242.985-1.306 1.652-2.064.73-.82.85-.904.547-.431h1.033l.76 1.129-.34 1.166-1.064 1.347-.881 1.142-1.264 1.7-.79 1.36.073.11.188-.02 2.856-.606 1.543-.28 1.841-.315.833.388.091.395-.328.807-1.969.486-2.309.462-3.439.813-.042.03.049.061 1.549.146.662.036h1.622l3.02.225.79.522.474.638-.079.485-1.215.62-1.64-.389-3.829-.91-1.312-.329h-.182v.11l1.093 1.068 2.006 1.81 2.509 2.33.127.578-.322.455-.34-.049-2.205-1.657-.851-.747-1.926-1.62h-.128v.17l.444.649 2.345 3.521.122 1.08-.17.353-.608.213-.668-.122-1.374-1.925-1.415-2.167-1.143-1.943-.14.08-.674 7.254-.316.37-.729.28-.607-.461-.322-.747.322-1.476.389-1.924.315-1.53.286-1.9.17-.632-.012-.042-.14.018-1.434 1.967-2.18 2.945-1.726 1.845-.414.164-.717-.37.067-.662.401-.589 2.388-3.036 1.44-1.882.93-1.086-.006-.158h-.055L4.132 18.56l-1.13.146-.487-.456.061-.746.231-.243 1.908-1.312-.006.006z"
        static let openai = "M9.205 8.658v-2.26c0-.19.072-.333.238-.428l4.543-2.616c.619-.357 1.356-.523 2.117-.523 2.854 0 4.662 2.212 4.662 4.566 0 .167 0 .357-.024.547l-4.71-2.759a.797.797 0 00-.856 0l-5.97 3.473zm10.609 8.8V12.06c0-.333-.143-.57-.429-.737l-5.97-3.473 1.95-1.118a.433.433 0 01.476 0l4.543 2.617c1.309.76 2.189 2.378 2.189 3.948 0 1.808-1.07 3.473-2.76 4.163zM7.802 12.703l-1.95-1.142c-.167-.095-.239-.238-.239-.428V5.899c0-2.545 1.95-4.472 4.591-4.472 1 0 1.927.333 2.712.928L8.23 5.067c-.285.166-.428.404-.428.737v6.898zM12 15.128l-2.795-1.57v-3.33L12 8.658l2.795 1.57v3.33L12 15.128zm1.796 7.23c-1 0-1.927-.332-2.712-.927l4.686-2.712c.285-.166.428-.404.428-.737v-6.898l1.974 1.142c.167.095.238.238.238.428v5.233c0 2.545-1.974 4.472-4.614 4.472zm-5.637-5.303l-4.544-2.617c-1.308-.761-2.188-2.378-2.188-3.948A4.482 4.482 0 014.21 6.327v5.423c0 .333.143.571.428.738l5.947 3.449-1.95 1.118a.432.432 0 01-.476 0zm-.262 3.9c-2.688 0-4.662-2.021-4.662-4.519 0-.19.024-.38.047-.57l4.686 2.71c.286.167.571.167.856 0l5.97-3.448v2.26c0 .19-.07.333-.237.428l-4.543 2.616c-.619.357-1.356.523-2.117.523zm5.899 2.83a5.947 5.947 0 005.827-4.756C22.287 18.339 24 15.84 24 13.296c0-1.665-.713-3.282-1.998-4.448.119-.5.19-.999.19-1.498 0-3.401-2.759-5.947-5.946-5.947-.642 0-1.26.095-1.88.31A5.962 5.962 0 0010.205 0a5.947 5.947 0 00-5.827 4.757C1.713 5.447 0 7.945 0 10.49c0 1.666.713 3.283 1.998 4.448-.119.5-.19 1-.19 1.499 0 3.401 2.759 5.946 5.946 5.946.642 0 1.26-.095 1.88-.309a5.96 5.96 0 004.162 1.713z"
        static let gemini = "M20.616 10.835a14.147 14.147 0 01-4.45-3.001 14.111 14.111 0 01-3.678-6.452.503.503 0 00-.975 0 14.134 14.134 0 01-3.679 6.452 14.155 14.155 0 01-4.45 3.001c-.65.28-1.318.505-2.002.678a.502.502 0 000 .975c.684.172 1.35.397 2.002.677a14.147 14.147 0 014.45 3.001 14.112 14.112 0 013.679 6.453.502.502 0 00.975 0c.172-.685.397-1.351.677-2.003a14.145 14.145 0 013.001-4.45 14.113 14.113 0 016.453-3.678.503.503 0 000-.975 13.245 13.245 0 01-2.003-.678z"
        static let antigravity = "M21.751 22.607c1.34 1.005 3.35.335 1.508-1.508C17.73 15.74 18.904 1 12.037 1 5.17 1 6.342 15.74.815 21.1c-2.01 2.009.167 2.511 1.507 1.506 5.192-3.517 4.857-9.714 9.715-9.714 4.857 0 4.522 6.197 9.714 9.715z"
        static let grok = "M9.27 15.29l7.978-5.897c.391-.29.95-.177 1.137.272.98 2.369.542 5.215-1.41 7.169-1.951 1.954-4.667 2.382-7.149 1.406l-2.711 1.257c3.889 2.661 8.611 2.003 11.562-.953 2.341-2.344 3.066-5.539 2.388-8.42l.006.007c-.983-4.232.242-5.924 2.75-9.383.06-.082.12-.164.179-.248l-3.301 3.305v-.01L9.267 15.292M7.623 16.723c-2.792-2.67-2.31-6.801.071-9.184 1.761-1.763 4.647-2.483 7.166-1.425l2.705-1.25a7.808 7.808 0 00-1.829-1A8.975 8.975 0 005.984 5.83c-2.533 2.536-3.33 6.436-1.962 9.764 1.022 2.487-.653 4.246-2.34 6.022-.599.63-1.199 1.259-1.682 1.925l7.62-6.815"
        static let volcengine = [
            "M7.29 5.36L3.148 21.737a.215.215 0 00.203.261h8.29a.214.214 0 00.215-.261L7.7 5.359a.214.214 0 00-.41 0z",
            "M4.553 16.18l-1.406 5.558a.214.214 0 00.203.261h2.42-4.551a.214.214 0 01-.214-.26l2.275-8.961a.214.214 0 01.409 0l.864 3.402z",
            "M14.44.15a.214.214 0 00-.41 0L8.366 21.739a.214.214 0 00.214.261H19.9a.214.214 0 00.215-.261L14.44.151z",
            "M16.694 22h3.207a.215.215 0 00.214-.262l-1.839-6.993 1.164-4.592a.214.214 0 01.411 0l2.951 11.586a.214.214 0 01-.214.261h-5.894z",
            "M10.278 7.741L6.685 21.736a.214.214 0 00.214.264h7.17a.216.216 0 00.214-.166.216.216 0 000-.098L10.687 7.742a.214.214 0 00-.409 0z"
        ]
        static let volcengineColor = [
            "M19.44 10.153l-2.936 11.586a.215.215 0 00.214.261h5.87a.215.215 0 00.214-.261l-2.95-11.586a.214.214 0 00-.412 0zM3.28 12.778l-2.275 8.96A.214.214 0 001.22 22h4.532a.212.212 0 00.214-.165.214.214 0 000-.097l-2.276-8.96a.214.214 0 00-.41 0z",
            "M7.29 5.359L3.148 21.738a.215.215 0 00.203.261h8.29a.214.214 0 00.215-.261L7.7 5.358a.214.214 0 00-.41 0z",
            "M14.44.15a.214.214 0 00-.41 0L8.366 21.739a.214.214 0 00.214.261H19.9a.216.216 0 00.171-.078.214.214 0 00.044-.183L14.439.15z",
            "M10.278 7.741L6.685 21.736a.214.214 0 00.214.264h7.17a.215.215 0 00.214-.264L10.688 7.741a.214.214 0 00-.41 0z"
        ]
        static let deepseek = "M23.748 4.482c-.254-.124-.364.113-.512.234-.051.039-.094.09-.137.136-.372.397-.806.657-1.373.626-.829-.046-1.537.214-2.163.848-.133-.782-.575-1.248-1.247-1.548-.352-.156-.708-.311-.955-.65-.172-.241-.219-.51-.305-.774-.055-.16-.11-.323-.293-.35-.2-.031-.278.136-.356.276-.313.572-.434 1.202-.422 1.84.027 1.436.633 2.58 1.838 3.393.137.093.172.187.129.323-.082.28-.18.552-.266.833-.055.179-.137.217-.329.14a5.526 5.526 0 01-1.736-1.18c-.857-.828-1.631-1.742-2.597-2.458a11.365 11.365 0 00-.689-.471c-.985-.957.13-1.743.388-1.836.27-.098.093-.432-.779-.428-.872.004-1.67.295-2.687.684a3.055 3.055 0 01-.465.137 9.597 9.597 0 00-2.883-.102c-1.885.21-3.39 1.102-4.497 2.623C.082 8.606-.231 10.684.152 12.85c.403 2.284 1.569 4.175 3.36 5.653 1.858 1.533 3.997 2.284 6.438 2.14 1.482-.085 3.133-.284 4.994-1.86.47.234.962.327 1.78.397.63.059 1.236-.03 1.705-.128.735-.156.684-.837.419-.961-2.155-1.004-1.682-.595-2.113-.926 1.096-1.296 2.746-2.642 3.392-7.003.05-.347.007-.565 0-.845-.004-.17.035-.237.23-.256a4.173 4.173 0 001.545-.475c1.396-.763 1.96-2.015 2.093-3.517.02-.23-.004-.467-.247-.588zM11.581 18c-2.089-1.642-3.102-2.183-3.52-2.16-.392.024-.321.471-.235.763.09.288.207.486.371.739.114.167.192.416-.113.603-.673.416-1.842-.14-1.897-.167-1.361-.802-2.5-1.86-3.301-3.307-.774-1.393-1.224-2.887-1.298-4.482-.02-.386.093-.522.477-.592a4.696 4.696 0 011.529-.039c2.132.312 3.946 1.265 5.468 2.774.868.86 1.525 1.887 2.202 2.891.72 1.066 1.494 2.082 2.48 2.914.348.292.625.514.891.677-.802.09-2.14.11-3.054-.614zm1-6.44a.306.306 0 01.415-.287.302.302 0 01.2.288.306.306 0 01-.31.307.303.303 0 01-.304-.308zm3.11 1.596c-.2.081-.399.151-.59.16a1.245 1.245 0 01-.798-.254c-.274-.23-.47-.358-.552-.758a1.73 1.73 0 01.016-.588c.07-.327-.008-.537-.239-.727-.187-.156-.426-.199-.688-.199a.559.559 0 01-.254-.078c-.11-.054-.2-.19-.114-.358.028-.054.16-.186.192-.21.356-.202.767-.136 1.146.016.352.144.618.408 1.001.782.391.451.462.576.685.914.176.265.336.537.445.848.067.195-.019.354-.25.452z"
        static let kimi = [
            "M21.846 0a1.923 1.923 0 110 3.846H20.15a.226.226 0 01-.227-.226V1.923C19.923.861 20.784 0 21.846 0z",
            "M11.065 11.199l7.257-7.2c.137-.136.06-.41-.116-.41H14.3a.164.164 0 00-.117.051l-7.82 7.756c-.122.12-.302.013-.302-.179V3.82c0-.127-.083-.23-.185-.23H3.186c-.103 0-.186.103-.186.23V19.77c0 .128.083.23.186.23h2.69c.103 0 .186-.102.186-.23v-3.25c0-.069.025-.135.069-.178l2.424-2.406a.158.158 0 01.205-.023l6.484 4.772a7.677 7.677 0 003.453 1.283c.108.012.2-.095.2-.23v-3.06c0-.117-.07-.212-.164-.227a5.028 5.028 0 01-2.027-.807l-5.613-4.064c-.117-.078-.132-.279-.028-.381z"
        ]
        static let glm = "M12.105 2L9.927 4.953H.653L2.83 2h9.276zM23.254 19.048L21.078 22h-9.242l2.174-2.952h9.244zM24 2L9.264 22H0L14.736 2H24z"
        static let openrouter = "M18.654 3.87a5.087 5.087 0 110 10.174L23.7 19.09c.64.641.187 1.737-.72 1.737H8.48a8.479 8.479 0 010-16.958h10.175zM8.479 7.26a5.087 5.087 0 100 10.176 5.087 5.087 0 000-10.175z"
        static let qwen = "M19.713 2.825h-5.907c0-.251-.066-.503-.196-.728L12.819.728A1.46 1.46 0 0 0 11.559 0h-1.58c-.52 0-1 .275-1.26.728l-2.42 4.19a1.45 1.45 0 0 0 0 1.453l.791 1.37c.26.448.74.727 1.26.727h11.36c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-.79-1.37a1.46 1.46 0 0 0-1.26-.728zM.195 9.905l2.951 5.115a1.46 1.46 0 0 0-.531.531l-.791 1.37a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h4.84c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451L5.086 7.083a1.46 1.46 0 0 0-1.26-.728h-1.58c-.52 0-1 .276-1.26.728l-.79 1.37a1.45 1.45 0 0 0 0 1.452m15.888 13.367 2.951-5.115c.217.125.469.196.728.196h1.582c.52 0 1-.275 1.26-.728l.79-1.37a1.45 1.45 0 0 0 0-1.451l-2.42-4.191a1.46 1.46 0 0 0-1.259-.728h-1.582c-.52 0-1 .276-1.259.728l-5.678 9.838a1.45 1.45 0 0 0 0 1.452l.79 1.37c.26.448.74.727 1.26.727h1.582c.52 0 1-.275 1.26-.728z"
        static let minimax = "M16.278 2c1.156 0 2.093.927 2.093 2.07v12.501a.74.74 0 00.744.709.74.74 0 00.743-.709V9.099a2.06 2.06 0 012.071-2.049A2.06 2.06 0 0124 9.1v6.561a.649.649 0 01-.652.645.649.649 0 01-.653-.645V9.1a.762.762 0 00-.766-.758.762.762 0 00-.766.758v7.472a2.037 2.037 0 01-2.048 2.026 2.037 2.037 0 01-2.048-2.026v-12.5a.785.785 0 00-.788-.753.785.785 0 00-.789.752l-.001 15.904A2.037 2.037 0 0113.441 22a2.037 2.037 0 01-2.048-2.026V18.04c0-.356.292-.645.652-.645.36 0 .652.289.652.645v1.934c0 .263.142.506.372.638.23.131.514.131.744 0a.734.734 0 00.372-.638V4.07c0-1.143.937-2.07 2.093-2.07zm-5.674 0c1.156 0 2.093.927 2.093 2.07v11.523a.648.648 0 01-.652.645.648.648 0 01-.652-.645V4.07a.785.785 0 00-.789-.78.785.785 0 00-.789.78v14.013a2.06 2.06 0 01-2.07 2.048 2.06 2.06 0 01-2.071-2.048V9.1a.762.762 0 00-.766-.758.762.762 0 00-.766.758v3.8a2.06 2.06 0 01-2.071 2.049A2.06 2.06 0 010 12.9v-1.378c0-.357.292-.646.652-.646.36 0 .653.29.653.646V12.9c0 .418.343.757.766.757s.766-.339.766-.757V9.099a2.06 2.06 0 012.07-2.048 2.06 2.06 0 012.071 2.048v8.984c0 .419.343.758.767.758.423 0 .766-.339.766-.758V4.07c0-1.143.937-2.07 2.093-2.07z"
        static let ollama = "M7.905 1.09c.216.085.411.225.588.41.295.306.544.744.734 1.263.191.522.315 1.1.362 1.68a5.054 5.054 0 012.049-.636l.051-.004c.87-.07 1.73.087 2.48.474.101.053.2.11.297.17.05-.569.172-1.134.36-1.644.19-.52.439-.957.733-1.264a1.67 1.67 0 01.589-.41c.257-.1.53-.118.796-.042.401.114.745.368 1.016.737.248.337.434.769.561 1.287.23.934.27 2.163.115 3.645l.053.04.026.019c.757.576 1.284 1.397 1.563 2.35.435 1.487.216 3.155-.534 4.088l-.018.021.002.003c.417.762.67 1.567.724 2.4l.002.03c.064 1.065-.2 2.137-.814 3.19l-.007.01.01.024c.472 1.157.62 2.322.438 3.486l-.006.039a.651.651 0 01-.747.536.648.648 0 01-.54-.742c.167-1.033.01-2.069-.48-3.123a.643.643 0 01.04-.617l.004-.006c.604-.924.854-1.83.8-2.72-.046-.779-.325-1.544-.8-2.273a.644.644 0 01.18-.886l.009-.006c.243-.159.467-.565.58-1.12a4.229 4.229 0 00-.095-1.974c-.205-.7-.58-1.284-1.105-1.683-.595-.454-1.383-.673-2.38-.61a.653.653 0 01-.632-.371c-.314-.665-.772-1.141-1.343-1.436a3.288 3.288 0 00-1.772-.332c-1.245.099-2.343.801-2.67 1.686a.652.652 0 01-.61.425c-1.067.002-1.893.252-2.497.703-.522.39-.878.935-1.066 1.588a4.07 4.07 0 00-.068 1.886c.112.558.331 1.02.582 1.269l.008.007c.212.207.257.53.109.785-.36.622-.629 1.549-.673 2.44-.05 1.018.186 1.902.719 2.536l.016.019a.643.643 0 01.095.69c-.576 1.236-.753 2.252-.562 3.052a.652.652 0 01-1.269.298c-.243-1.018-.078-2.184.473-3.498l.014-.035-.008-.012a4.339 4.339 0 01-.598-1.309l-.005-.019a5.764 5.764 0 01-.177-1.785c.044-.91.278-1.842.622-2.59l.012-.026-.002-.002c-.293-.418-.51-.953-.63-1.545l-.005-.024a5.352 5.352 0 01.093-2.49c.262-.915.777-1.701 1.536-2.269.06-.045.123-.09.186-.132-.159-1.493-.119-2.73.112-3.67.127-.518.314-.95.562-1.287.27-.368.614-.622 1.015-.737.266-.076.54-.059.797.042zm4.116 9.09c.936 0 1.8.313 2.446.855.63.527 1.005 1.235 1.005 1.94 0 .888-.406 1.58-1.133 2.022-.62.375-1.451.557-2.403.557-1.009 0-1.871-.259-2.493-.734-.617-.47-.963-1.13-.963-1.845 0-.707.398-1.417 1.056-1.946.668-.537 1.55-.849 2.485-.849zm0 .896a3.07 3.07 0 00-1.916.65c-.461.37-.722.835-.722 1.25 0 .428.21.829.61 1.134.455.347 1.124.548 1.943.548.799 0 1.473-.147 1.932-.426.463-.28.7-.686.7-1.257 0-.423-.246-.89-.683-1.256-.484-.405-1.14-.643-1.864-.643zm.662 1.21l.004.004c.12.151.095.37-.056.49l-.292.23v.446a.375.375 0 01-.376.373.375.375 0 01-.376-.373v-.46l-.271-.218a.347.347 0 01-.052-.49.353.353 0 01.494-.051l.215.172.22-.174a.353.353 0 01.49.051zm-5.04-1.919c.478 0 .867.39.867.871a.87.87 0 01-.868.871.87.87 0 01-.867-.87.87.87 0 01.867-.872zm8.706 0c.48 0 .868.39.868.871a.87.87 0 01-.868.871.87.87 0 01-.867-.87.87.87 0 01.867-.872zM7.44 2.3l-.003.002a.659.659 0 00-.285.238l-.005.006c-.138.189-.258.467-.348.832-.17.692-.216 1.631-.124 2.782.43-.128.899-.208 1.404-.237l.01-.001.019-.034c.046-.082.095-.161.148-.239.123-.771.022-1.692-.253-2.444-.134-.364-.297-.65-.453-.813a.628.628 0 00-.107-.09L7.44 2.3zm9.174.04l-.002.001a.628.628 0 00-.107.09c-.156.163-.32.45-.453.814-.29.794-.387 1.776-.23 2.572l.058.097.008.014h.03a5.184 5.184 0 011.466.212c.086-1.124.038-2.043-.128-2.722-.09-.365-.21-.643-.349-.832l-.004-.006a.659.659 0 00-.285-.239h-.004z"
        static let cursor = "M22.106 5.68L12.5.135a.998.998 0 00-.998 0L1.893 5.68a.84.84 0 00-.419.726v11.186c0 .3.16.577.42.727l9.607 5.547a.999.999 0 00.998 0l9.608-5.547a.84.84 0 00.42-.727V6.407a.84.84 0 00-.42-.726zm-.603 1.176L12.228 22.92c-.063.108-.228.064-.228-.061V12.34a.59.59 0 00-.295-.51l-9.11-5.26c-.107-.062-.063-.228.062-.228h18.55c.264 0 .428.286.296.514z"
        static let copilot = "M19.245 5.364c1.322 1.36 1.877 3.216 2.11 5.817.622 0 1.2.135 1.592.654l.73.964c.21.278.323.61.323.955v2.62c0 .339-.173.669-.453.868C20.239 19.602 16.157 21.5 12 21.5c-4.6 0-9.205-2.583-11.547-4.258-.28-.2-.452-.53-.453-.868v-2.62c0-.345.113-.679.321-.956l.73-.963c.392-.517.974-.654 1.593-.654l.029-.297c.25-2.446.81-4.213 2.082-5.52 2.461-2.54 5.71-2.851 7.146-2.864h.198c1.436.013 4.685.323 7.146 2.864zm-7.244 4.328c-.284 0-.613.016-.962.05-.123.447-.305.85-.57 1.108-1.05 1.023-2.316 1.18-2.994 1.18-.638 0-1.306-.13-1.851-.464-.516.165-1.012.403-1.044.996a65.882 65.882 0 00-.063 2.884l-.002.48c-.002.563-.005 1.126-.013 1.69.002.326.204.63.51.765 2.482 1.102 4.83 1.657 6.99 1.657 2.156 0 4.504-.555 6.985-1.657a.854.854 0 00.51-.766c.03-1.682.006-3.372-.076-5.053-.031-.596-.528-.83-1.046-.996-.546.333-1.212.464-1.85.464-.677 0-1.942-.157-2.993-1.18-.266-.258-.447-.661-.57-1.108-.32-.032-.64-.049-.96-.05zm-2.525 4.013c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zm5 0c.539 0 .976.426.976.95v1.753c0 .525-.437.95-.976.95a.964.964 0 01-.976-.95v-1.752c0-.525.437-.951.976-.951zM7.635 5.087c-1.05.102-1.935.438-2.385.906-.975 1.037-.765 3.668-.21 4.224.405.394 1.17.657 1.995.657h.09c.649-.013 1.785-.176 2.73-1.11.435-.41.705-1.433.675-2.47-.03-.834-.27-1.52-.63-1.813-.39-.336-1.275-.482-2.265-.394zm6.465.394c-.36.292-.6.98-.63 1.813-.03 1.037.24 2.06.675 2.47.968.957 2.136 1.104 2.776 1.11h.044c.825 0 1.59-.263 1.995-.657.555-.556.765-3.187-.21-4.224-.45-.468-1.335-.804-2.385-.906-.99-.088-1.875.058-2.265.394zM12 7.615c-.24 0-.525.015-.84.044.03.16.045.336.06.526l-.001.159a2.94 2.94 0 01-.014.25c.225-.022.425-.027.612-.028h.366c.187 0 .387.006.612.028-.015-.146-.015-.277-.015-.409.015-.19.03-.365.06-.526a9.29 9.29 0 00-.84-.044z"
        static let stepfun = "M22.012 0h1.032v.927H24v.968h-.956V3.78h-1.032V1.896h-1.878v-.97h1.878V0zM2.6 12.371V1.87h.969v10.502h-.97zm10.423.66h10.95v.918h-6.208v9.579h-4.742V13.03zM5.629 3.333v12.356H0v4.51h10.386V8L20.859 8l-.003-4.668-15.227.001z"
        static let lmStudio = [
            "M2.84 2a1.273 1.273 0 100 2.547h14.107a1.273 1.273 0 100-2.547H2.84zM7.935 5.33a1.273 1.273 0 000 2.548H22.04a1.274 1.274 0 000-2.547H7.935zM3.624 9.935c0-.704.57-1.274 1.274-1.274h14.106a1.274 1.274 0 010 2.547H4.898c-.703 0-1.274-.57-1.274-1.273zM1.273 12.188a1.273 1.273 0 100 2.547H15.38a1.274 1.274 0 000-2.547H1.273zM3.624 16.792c0-.704.57-1.274 1.274-1.274h14.106a1.273 1.273 0 110 2.547H4.898c-.703 0-1.274-.57-1.274-1.273zM13.029 18.849a1.273 1.273 0 100 2.547h9.698a1.273 1.273 0 100-2.547h-9.698z",
            "M2.84 2a1.273 1.273 0 100 2.547h10.287a1.274 1.274 0 000-2.547H2.84zM7.935 5.33a1.273 1.273 0 000 2.548H18.22a1.274 1.274 0 000-2.547H7.935zM3.624 9.935c0-.704.57-1.274 1.274-1.274h10.286a1.273 1.273 0 010 2.547H4.898c-.703 0-1.274-.57-1.274-1.273zM1.273 12.188a1.273 1.273 0 100 2.547H11.56a1.274 1.274 0 000-2.547H1.273zM3.624 16.792c0-.704.57-1.274 1.274-1.274h10.286a1.273 1.273 0 110 2.547H4.898c-.703 0-1.274-.57-1.274-1.273zM13.029 18.849a1.273 1.273 0 100 2.547h5.78a1.273 1.273 0 100-2.547h-5.78z"
        ]
    }

    static let claude = VGSVGPath.parse(Raw.claude)
    static let openai = VGSVGPath.parse(Raw.openai)
    static let gemini = VGSVGPath.parse(Raw.gemini)
    static let antigravity = VGSVGPath.parse(Raw.antigravity)
    static let grok = VGSVGPath.parse(Raw.grok)
    static let volcengine = Raw.volcengine.map(VGSVGPath.parse)
    static let volcengineColor = Raw.volcengineColor.map(VGSVGPath.parse)
    static let deepseek = VGSVGPath.parse(Raw.deepseek)
    static let kimi = Raw.kimi.map(VGSVGPath.parse)
    static let glm = VGSVGPath.parse(Raw.glm)
    static let openrouter = VGSVGPath.parse(Raw.openrouter)
    static let qwen = VGSVGPath.parse(Raw.qwen)
    static let minimax = VGSVGPath.parse(Raw.minimax)
    static let ollama = VGSVGPath.parse(Raw.ollama)
    static let cursor = VGSVGPath.parse(Raw.cursor)
    static let copilot = VGSVGPath.parse(Raw.copilot)
    static let stepfun = VGSVGPath.parse(Raw.stepfun)
    static let lmStudio = Raw.lmStudio.map(VGSVGPath.parse)
}

// MARK: - 官方品牌标识与配色系统（零外部资源依赖）

public enum VGBrand: Hashable {
    case claude
    case openai
    case gemini
    case antigravity
    case grok
    case volcano
    case deepseek
    case kimi
    case glm
    case openrouter
    case qwen
    case minimax
    case ollama
    case lmStudio
    case localModel
    case cursor
    case copilot
    case stepfun
    case generic(String)

    /// 供自测校验全部 17 个正版官方 SVG 路径的解析与边界正确性。
    static var allOfficialSVGPathsForTest: [(name: String, d: String)] {
        var items: [(String, String)] = [
            ("claude", VGOfficialBrandPaths.Raw.claude),
            ("openai", VGOfficialBrandPaths.Raw.openai),
            ("gemini", VGOfficialBrandPaths.Raw.gemini),
            ("antigravity", VGOfficialBrandPaths.Raw.antigravity),
            ("grok", VGOfficialBrandPaths.Raw.grok),
            ("deepseek", VGOfficialBrandPaths.Raw.deepseek),
            ("glm", VGOfficialBrandPaths.Raw.glm),
            ("openrouter", VGOfficialBrandPaths.Raw.openrouter),
            ("qwen", VGOfficialBrandPaths.Raw.qwen),
            ("minimax", VGOfficialBrandPaths.Raw.minimax),
            ("ollama", VGOfficialBrandPaths.Raw.ollama),
            ("cursor", VGOfficialBrandPaths.Raw.cursor),
            ("copilot", VGOfficialBrandPaths.Raw.copilot),
            ("stepfun", VGOfficialBrandPaths.Raw.stepfun)
        ]
        for (i, d) in VGOfficialBrandPaths.Raw.volcengine.enumerated() { items.append(("volcengine.\(i)", d)) }
        for (i, d) in VGOfficialBrandPaths.Raw.volcengineColor.enumerated() { items.append(("volcengineColor.\(i)", d)) }
        for (i, d) in VGOfficialBrandPaths.Raw.kimi.enumerated() { items.append(("kimi.\(i)", d)) }
        for (i, d) in VGOfficialBrandPaths.Raw.lmStudio.enumerated() { items.append(("lmStudio.\(i)", d)) }
        return items
    }

    /// 从平台名、上游名或模型 ID 识别所属官方品牌（自动剥离常见路由前缀）。
    public static func detect(from name: String) -> VGBrand {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // 剥离多段路由前缀，例如 anthropic/claude-opus-5.5、models/gemini-3.8、kiro/claude-opus-5.5
        while let slash = s.firstIndex(of: "/") {
            let prefix = String(s[..<slash])
            if ["anthropic", "openai", "google", "models", "kiro", "meta-llama", "x-ai", "xai",
                "deepseek", "moonshotai", "zhipuai", "qwen", "minimax", "stepfun", "openrouter"].contains(prefix) {
                let next = String(s[s.index(after: slash)...])
                if !next.isEmpty {
                    s = next
                    continue
                }
            }
            break
        }
        if s.contains("claude") || s.contains("anthropic") || s.contains("opus") || s.contains("sonnet") || s.contains("haiku") || s.contains("fable") {
            return .claude
        }
        if s.contains("codex") || s.contains("openai") || s.contains("chatgpt")
            || s.hasPrefix("gpt-") || s.hasPrefix("gpt4") || s.hasPrefix("gpt5") || s.hasPrefix("gpt6") || s.contains("gpt-")
            || s.hasPrefix("o1-") || s.hasPrefix("o3-") || s.hasPrefix("o4-") || s == "o1" || s == "o3" || s == "o4" {
            return .openai
        }
        if s.contains("gemini") { return .gemini }
        if s.contains("antigravity") || s == "agy" || s.hasPrefix("agy ") || s.contains("agy-") { return .antigravity }
        if s.contains("grok") || s.contains("xai") || s.contains("x-ai") { return .grok }
        if s.contains("火山") || s.contains("volcano") || s.contains("volces") || s.contains("ark") || s.contains("doubao") || s.contains("豆包") {
            return .volcano
        }
        if s.contains("deepseek") { return .deepseek }
        if s.contains("kimi") || s.contains("moonshot") { return .kimi }
        if s.contains("glm") || s.contains("智谱") || s.contains("zhipu") || s.contains("bigmodel") { return .glm }
        if s.contains("openrouter") { return .openrouter }
        if s.contains("qwen") || s.contains("阿里") || s.contains("百炼") || s.contains("bailian") || s.contains("alibaba") || s.contains("dashscope") || s.contains("tongyi") {
            return .qwen
        }
        if s.contains("minimax") { return .minimax }
        if s.contains("ollama") || (s.contains("llama.cpp") == false && s.contains("llama")) {
            return .ollama
        }
        if s.contains("lm studio") { return .lmStudio }
        if s.contains("mlx") || s.contains("llama.cpp") { return .localModel }
        if s.contains("cursor") { return .cursor }
        if s.contains("copilot") { return .copilot }
        if s.contains("step-") || s.contains("stepfun") || s.contains("阶跃") { return .stepfun }
        let letter = name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "•"
        return .generic(letter)
    }

    /// 是否在勋章/徽章内启用官方多色标识（Gemini 四色星、火山蓝青双峰、Kimi 蓝点）。
    public var usesOfficialMultiColorMark: Bool {
        switch self {
        case .gemini, .volcano, .kimi:
            return true
        default:
            return false
        }
    }

    /// 24×24 画布内视觉光学缩放，使细线条和小占比图形与实心图形视觉体量一致。
    public var opticalScale: CGFloat {
        switch self {
        case .ollama: return 1.10
        case .gemini, .deepseek: return 1.06
        case .claude, .openai, .grok: return 1.02
        default: return 1.00
        }
    }

    /// 徽章底色官方渐变。
    public var badgeGradient: [Color] {
        switch self {
        case .claude:
            return [Color(red: 0.851, green: 0.467, blue: 0.341), Color(red: 0.722, green: 0.322, blue: 0.196)] // #D97757 -> #B85232
        case .openai:
            return [Color(red: 0.063, green: 0.639, blue: 0.498), Color(red: 0.043, green: 0.478, blue: 0.373)] // #10A37F -> #0B7A5F
        case .gemini:
            return [Color(red: 0.192, green: 0.525, blue: 1.0), Color(red: 0.031, green: 0.725, blue: 0.384)]   // #3186FF -> #08B962
        case .antigravity:
            return [Color(red: 0.259, green: 0.522, blue: 0.957), Color(red: 0.486, green: 0.361, blue: 0.980)] // #4285F4 -> #7C5CFA
        case .grok:
            return [Color(red: 0.110, green: 0.122, blue: 0.157), Color(red: 0.047, green: 0.055, blue: 0.075)] // #1C1F28 -> #0C0E13
        case .volcano:
            return [Color(red: 0.0, green: 0.431, blue: 1.0), Color(red: 0.0, green: 0.898, blue: 0.898)]       // #006EFF -> #00E5E5
        case .deepseek:
            return [Color(red: 0.302, green: 0.420, blue: 0.996), Color(red: 0.169, green: 0.271, blue: 0.847)] // #4D6BFE -> #2B45D8
        case .kimi:
            return [Color(red: 0.090, green: 0.514, blue: 1.0), Color(red: 0.067, green: 0.345, blue: 0.824)]   // #1783FF -> #1158D2
        case .glm:
            return [Color(red: 0.220, green: 0.349, blue: 1.0), Color(red: 0.141, green: 0.204, blue: 0.784)]   // #3859FF -> #2434C8
        case .openrouter:
            return [Color(red: 0.388, green: 0.400, blue: 0.945), Color(red: 0.263, green: 0.220, blue: 0.792)] // #6366F1 -> #4338CA
        case .qwen:
            return [Color(red: 0.380, green: 0.361, blue: 0.929), Color(red: 0.275, green: 0.231, blue: 0.831)] // #615CED -> #463BD4
        case .minimax:
            return [Color(red: 0.886, green: 0.086, blue: 0.494), Color(red: 0.996, green: 0.376, blue: 0.235)] // #E2167E -> #FE603C
        case .ollama:
            return [Color(red: 0.114, green: 0.125, blue: 0.165), Color(red: 0.063, green: 0.071, blue: 0.098)] // #1D202A -> #101219
        case .lmStudio:
            return [Color(red: 0.427, green: 0.157, blue: 0.851), Color(red: 0.298, green: 0.114, blue: 0.584)] // #6D28D9 -> #4C1D95
        case .localModel:
            return [Color(red: 0.486, green: 0.227, blue: 0.929), Color(red: 0.357, green: 0.129, blue: 0.714)] // #7C3AED -> #5B21B6
        case .cursor:
            return [Color(red: 0.165, green: 0.165, blue: 0.188), Color(red: 0.094, green: 0.094, blue: 0.106)] // #2A2A30 -> #18181B
        case .copilot:
            return [Color(red: 0.165, green: 0.192, blue: 0.243), Color(red: 0.086, green: 0.102, blue: 0.133)] // #2A313E -> #161A22
        case .stepfun:
            return [Color(red: 0.004, green: 0.663, blue: 1.0), Color(red: 0.004, green: 0.376, blue: 1.0)]     // #01A9FF -> #0160FF
        case .generic(let ch):
            let palettes: [[Color]] = [
                [Color(red: 0.24, green: 0.66, blue: 0.98), Color(red: 0.16, green: 0.42, blue: 0.84)],
                [Color(red: 0.24, green: 0.80, blue: 0.64), Color(red: 0.10, green: 0.52, blue: 0.48)],
                [Color(red: 0.96, green: 0.58, blue: 0.22), Color(red: 0.80, green: 0.32, blue: 0.24)]
            ]
            let idx = abs(ch.unicodeScalars.reduce(0) { $0 + Int($1.value) }) % palettes.count
            return palettes[idx]
        }
    }

    /// 品牌主强调色（用于背景氛围光、统计柱、圆环中心微标）。
    public var accentColor: Color {
        switch self {
        case .claude: return Color(red: 0.851, green: 0.467, blue: 0.341)      // #D97757
        case .openai: return Color(red: 0.063, green: 0.639, blue: 0.498)      // #10A37F
        case .gemini: return Color(red: 0.192, green: 0.525, blue: 1.0)        // #3186FF
        case .antigravity: return Color(red: 0.259, green: 0.522, blue: 0.957) // #4285F4
        case .grok: return Color(red: 0.604, green: 0.635, blue: 0.698)        // #9AA2B2
        case .volcano: return Color(red: 0.0, green: 0.431, blue: 1.0)         // #006EFF
        case .deepseek: return Color(red: 0.302, green: 0.420, blue: 0.996)    // #4D6BFE
        case .kimi: return Color(red: 0.090, green: 0.514, blue: 1.0)          // #1783FF
        case .glm: return Color(red: 0.220, green: 0.349, blue: 1.0)           // #3859FF
        case .openrouter: return Color(red: 0.388, green: 0.400, blue: 0.945)  // #6366F1
        case .qwen: return Color(red: 0.380, green: 0.361, blue: 0.929)        // #615CED
        case .minimax: return Color(red: 0.886, green: 0.086, blue: 0.494)     // #E2167E
        case .ollama: return Color(red: 0.545, green: 0.361, blue: 0.965)      // #8B5CF6
        case .lmStudio: return Color(red: 0.427, green: 0.157, blue: 0.851)    // #6D28D9
        case .localModel: return Color(red: 0.486, green: 0.227, blue: 0.929)  // #7C3AED
        case .cursor: return Color(red: 0.443, green: 0.443, blue: 0.478)      // #71717A
        case .copilot: return Color(red: 0.353, green: 0.482, blue: 0.973)
        case .stepfun: return Color(red: 0.004, green: 0.663, blue: 1.0)       // #01A9FF
        case .generic: return Color(red: 0.30, green: 0.64, blue: 1.0)
        }
    }

    /// 徽章内图形默认色。
    public var glyphColor: Color { .white }

    /// 浅底上独立渲染矢量微标时的自适应品牌色（避免暗色徽标在暗底消失、浅色在亮底发灰）。
    public func markTint(for scheme: ColorScheme) -> Color {
        switch self {
        case .grok, .cursor, .copilot:
            return scheme == .dark ? Color(red: 0.84, green: 0.86, blue: 0.90) : Color(red: 0.16, green: 0.18, blue: 0.22)
        case .ollama:
            return scheme == .dark ? Color(red: 0.90, green: 0.91, blue: 0.96) : Color(red: 0.12, green: 0.13, blue: 0.18)
        default:
            return accentColor
        }
    }

    /// 亮色模式下勋章/徽章本身是否为浅底（用于补足细微深色收边）。
    public func usesLightMedallion(scheme: ColorScheme) -> Bool {
        guard scheme == .light else { return false }
        switch self {
        case .gemini, .volcano, .kimi, .ollama:
            return true
        default:
            return false
        }
    }

    /// Apple Watch 双同心环外环官方配色（周/主额度）。
    public func ringOuterColors(scheme: ColorScheme) -> [Color] {
        switch self {
        case .claude:
            return [Color(red: 0.910, green: 0.533, blue: 0.392), Color(red: 0.784, green: 0.337, blue: 0.204)]
        case .openai:
            return [Color(red: 0.098, green: 0.765, blue: 0.490), Color(red: 0.051, green: 0.541, blue: 0.416)]
        case .gemini:
            return [Color(red: 0.192, green: 0.525, blue: 1.0), Color(red: 0.114, green: 0.631, blue: 0.949), Color(red: 0.031, green: 0.725, blue: 0.384)]
        case .antigravity:
            return [Color(red: 0.259, green: 0.522, blue: 0.957), Color(red: 0.486, green: 0.361, blue: 0.980)]
        case .grok:
            return scheme == .dark
                ? [Color(red: 0.839, green: 0.859, blue: 0.894), Color(red: 0.518, green: 0.549, blue: 0.612)]
                : [Color(red: 0.294, green: 0.333, blue: 0.388), Color(red: 0.122, green: 0.161, blue: 0.216)]
        case .volcano:
            return [Color(red: 0.0, green: 0.431, blue: 1.0), Color(red: 0.0, green: 0.898, blue: 0.898)]
        case .kimi:
            return [Color(red: 0.220, green: 0.741, blue: 0.973), Color(red: 0.090, green: 0.514, blue: 1.0)]
        case .deepseek:
            return [Color(red: 0.302, green: 0.420, blue: 0.996), Color(red: 0.220, green: 0.659, blue: 1.0)]
        case .glm:
            return [Color(red: 0.220, green: 0.349, blue: 1.0), Color(red: 0.388, green: 0.400, blue: 0.945)]
        case .openrouter:
            return [Color(red: 0.388, green: 0.400, blue: 0.945), Color(red: 0.545, green: 0.361, blue: 0.965)]
        case .qwen:
            return [Color(red: 0.380, green: 0.361, blue: 0.929), Color(red: 0.608, green: 0.447, blue: 0.796)]
        case .minimax:
            return [Color(red: 0.886, green: 0.086, blue: 0.494), Color(red: 0.996, green: 0.376, blue: 0.235)]
        case .stepfun:
            return [Color(red: 0.004, green: 0.663, blue: 1.0), Color(red: 0.004, green: 0.376, blue: 1.0)]
        default:
            return [accentColor, accentColor.opacity(0.72)]
        }
    }

    /// Apple Watch 双同心环内环官方配色（5H 额度）。
    public func ringInnerColors(scheme: ColorScheme) -> [Color] {
        switch self {
        case .claude:
            return [Color(red: 0.953, green: 0.678, blue: 0.510), Color(red: 0.851, green: 0.467, blue: 0.341)]
        case .openai:
            return [Color(red: 0.204, green: 0.827, blue: 0.600), Color(red: 0.063, green: 0.639, blue: 0.498)]
        case .gemini:
            return [Color(red: 0.192, green: 0.525, blue: 1.0), Color(red: 0.031, green: 0.725, blue: 0.384)]
        case .volcano:
            return [Color(red: 0.0, green: 0.898, blue: 0.898), Color(red: 0.0, green: 0.431, blue: 1.0)]
        case .kimi:
            return [Color(red: 0.404, green: 0.851, blue: 0.980), Color(red: 0.090, green: 0.514, blue: 1.0)]
        case .minimax:
            return [Color(red: 0.996, green: 0.376, blue: 0.235), Color(red: 0.886, green: 0.086, blue: 0.494)]
        default:
            return [accentColor.opacity(0.95), accentColor.opacity(0.68)]
        }
    }

    /// 融合式圆形液态玻璃品牌勋章/徽章底色（深/浅自适应，贴合各官方 App Icon）。
    public func medallionFill(scheme: ColorScheme) -> [Color] {
        switch self {
        case .claude:
            return [Color(red: 0.851, green: 0.467, blue: 0.341), Color(red: 0.722, green: 0.322, blue: 0.196)] // #D97757 -> #B85232
        case .openai:
            return [Color(red: 0.063, green: 0.639, blue: 0.498), Color(red: 0.043, green: 0.478, blue: 0.373)] // #10A37F -> #0B7A5F
        case .gemini:
            return scheme == .dark
                ? [Color(red: 0.078, green: 0.098, blue: 0.169), Color(red: 0.043, green: 0.055, blue: 0.102)] // #14192B -> #0B0E1A
                : [Color.white, Color(red: 0.941, green: 0.957, blue: 0.988)]                                  // #FFFFFF -> #F0F4FC
        case .grok:
            return [Color(red: 0.110, green: 0.122, blue: 0.157), Color(red: 0.047, green: 0.055, blue: 0.075)] // #1C1F28 -> #0C0E13
        case .ollama:
            return scheme == .dark
                ? [Color(red: 0.114, green: 0.125, blue: 0.165), Color(red: 0.063, green: 0.071, blue: 0.098)] // #1D202A -> #101219
                : [Color.white, Color(red: 0.937, green: 0.949, blue: 0.973)]                                  // #FFFFFF -> #EFF2F8
        case .volcano:
            return scheme == .dark
                ? [Color(red: 0.055, green: 0.102, blue: 0.212), Color(red: 0.031, green: 0.063, blue: 0.133)] // #0E1A36 -> #081022
                : [Color.white, Color(red: 0.937, green: 0.961, blue: 1.0)]                                    // #FFFFFF -> #EFF5FF
        case .kimi:
            return scheme == .dark
                ? [Color(red: 0.090, green: 0.102, blue: 0.141), Color(red: 0.047, green: 0.055, blue: 0.082)] // #171A24 -> #0C0E15
                : [Color.white, Color(red: 0.945, green: 0.957, blue: 0.980)]                                  // #FFFFFF -> #F1F4FA
        case .minimax:
            return [Color(red: 0.886, green: 0.086, blue: 0.494), Color(red: 0.996, green: 0.376, blue: 0.235)] // #E2167E -> #FE603C
        case .stepfun:
            return [Color(red: 0.004, green: 0.663, blue: 1.0), Color(red: 0.004, green: 0.376, blue: 1.0)]     // #01A9FF -> #0160FF
        case .lmStudio:
            return [Color(red: 0.427, green: 0.157, blue: 0.851), Color(red: 0.298, green: 0.114, blue: 0.584)] // #6D28D9 -> #4C1D95
        default:
            return badgeGradient
        }
    }

    /// 勋章内多色流光渐变（供调用方兼容保留；Gemini 官方 4 色已内置于 officialColor 渲染）。
    public var medallionMarkGradient: [Color]? {
        nil
    }

    /// 勋章内单色 Logo 着色。
    public func medallionMarkTint(scheme: ColorScheme) -> Color {
        switch self {
        case .ollama:
            return scheme == .dark ? .white : Color(red: 0.086, green: 0.094, blue: 0.125)
        case .kimi:
            return scheme == .dark ? .white : Color(red: 0.086, green: 0.098, blue: 0.133)
        case .claude:
            return Color(red: 1.0, green: 0.973, blue: 0.957)
        default:
            return .white
        }
    }
}

/// 正版官方矢量品牌徽标（11pt–64pt 均锐利，零外部依赖）。
public struct VGBrandMark: View {
    public let brand: VGBrand
    public var size: CGFloat = 14
    public var tint: Color? = nil
    public var gradient: [Color]? = nil
    public var officialColor: Bool = false

    public init(brand: VGBrand, size: CGFloat = 14, tint: Color? = nil, gradient: [Color]? = nil, officialColor: Bool = false) {
        self.brand = brand
        self.size = size
        self.tint = tint
        self.gradient = gradient
        self.officialColor = officialColor
    }

    public var body: some View {
        let fg = tint ?? brand.glyphColor
        Group {
            switch brand {
            case .localModel:
                Image(systemName: "cpu")
                    .font(.system(size: size * 0.88, weight: .semibold))
                    .foregroundColor(fg)
            case .generic(let ch):
                Text(ch)
                    .font(.system(size: size * 0.92, weight: .bold, design: .rounded))
                    .foregroundColor(fg)
            default:
                Canvas { context, canvasSize in
                    drawMark(in: &context, size: canvasSize, color: fg, gradient: gradient)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func drawMark(in ctx: inout GraphicsContext, size: CGSize, color: Color, gradient: [Color]?) {
        let w = size.width
        let h = size.height
        let scale = (min(w, h) / 24.0) * brand.opticalScale
        let tx = (w - 24.0 * scale) / 2.0
        let ty = (h - 24.0 * scale) / 2.0

        ctx.translateBy(x: tx, y: ty)
        ctx.scaleBy(x: scale, y: scale)

        let shading: GraphicsContext.Shading = {
            if let gradient, !gradient.isEmpty {
                return .linearGradient(
                    Gradient(colors: gradient),
                    startPoint: .zero,
                    endPoint: CGPoint(x: 24, y: 24)
                )
            }
            return .color(color)
        }()

        switch brand {
        case .claude:
            ctx.fill(VGOfficialBrandPaths.claude, with: shading, style: FillStyle(eoFill: false))

        case .openai:
            ctx.fill(VGOfficialBrandPaths.openai, with: shading, style: FillStyle(eoFill: true))

        case .gemini:
            if officialColor && gradient == nil {
                let p = VGOfficialBrandPaths.gemini
                ctx.fill(p, with: .color(Color(red: 0.192, green: 0.525, blue: 1.0))) // #3186FF
                ctx.fill(p, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.031, green: 0.725, blue: 0.384), location: 0), // #08B962
                        .init(color: Color(red: 0.031, green: 0.725, blue: 0.384).opacity(0), location: 1)
                    ]),
                    startPoint: CGPoint(x: 7, y: 15.5),
                    endPoint: CGPoint(x: 11, y: 12)
                ))
                ctx.fill(p, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.976, green: 0.271, blue: 0.263), location: 0), // #F94543
                        .init(color: Color(red: 0.976, green: 0.271, blue: 0.263).opacity(0), location: 1)
                    ]),
                    startPoint: CGPoint(x: 8, y: 5.5),
                    endPoint: CGPoint(x: 11.5, y: 11)
                ))
                ctx.fill(p, with: .linearGradient(
                    Gradient(stops: [
                        .init(color: Color(red: 0.980, green: 0.737, blue: 0.071), location: 0), // #FABC12
                        .init(color: Color(red: 0.980, green: 0.737, blue: 0.071).opacity(0), location: 0.46)
                    ]),
                    startPoint: CGPoint(x: 3.5, y: 13.5),
                    endPoint: CGPoint(x: 17.5, y: 12)
                ))
            } else {
                ctx.fill(VGOfficialBrandPaths.gemini, with: shading, style: FillStyle(eoFill: false))
            }

        case .antigravity:
            ctx.fill(VGOfficialBrandPaths.antigravity, with: shading, style: FillStyle(eoFill: false))

        case .grok:
            ctx.fill(VGOfficialBrandPaths.grok, with: shading, style: FillStyle(eoFill: true))

        case .volcano:
            if officialColor && gradient == nil {
                let cyan = Color(red: 0.0, green: 0.898, blue: 0.898) // #00E5E5
                let blue = Color(red: 0.0, green: 0.431, blue: 1.0)   // #006EFF
                let paths = VGOfficialBrandPaths.volcengineColor
                ctx.fill(paths[0], with: .color(cyan))
                ctx.fill(paths[1], with: .color(blue))
                ctx.fill(paths[2], with: .color(blue))
                ctx.fill(paths[3], with: .color(cyan))
            } else {
                let paths = VGOfficialBrandPaths.volcengine
                ctx.drawLayer { layer in
                    layer.opacity = 0.55
                    layer.fill(paths[0], with: shading)
                }
                ctx.fill(paths[1], with: shading, style: FillStyle(eoFill: true))
                ctx.drawLayer { layer in
                    layer.opacity = 0.55
                    layer.fill(paths[2], with: shading)
                }
                ctx.fill(paths[3], with: shading, style: FillStyle(eoFill: true))
                ctx.fill(paths[4], with: shading)
            }

        case .deepseek:
            ctx.fill(VGOfficialBrandPaths.deepseek, with: shading, style: FillStyle(eoFill: true))

        case .kimi:
            let paths = VGOfficialBrandPaths.kimi
            if officialColor && gradient == nil {
                ctx.fill(paths[0], with: .color(Color(red: 0.090, green: 0.514, blue: 1.0)), style: FillStyle(eoFill: true)) // #1783FF
                ctx.fill(paths[1], with: .color(color), style: FillStyle(eoFill: true))
            } else {
                ctx.fill(paths[0], with: shading, style: FillStyle(eoFill: true))
                ctx.fill(paths[1], with: shading, style: FillStyle(eoFill: true))
            }

        case .glm:
            ctx.fill(VGOfficialBrandPaths.glm, with: shading, style: FillStyle(eoFill: true))

        case .openrouter:
            ctx.fill(VGOfficialBrandPaths.openrouter, with: shading, style: FillStyle(eoFill: true))

        case .qwen:
            ctx.fill(VGOfficialBrandPaths.qwen, with: shading, style: FillStyle(eoFill: true))

        case .minimax:
            ctx.fill(VGOfficialBrandPaths.minimax, with: shading, style: FillStyle(eoFill: false))

        case .ollama:
            ctx.fill(VGOfficialBrandPaths.ollama, with: shading, style: FillStyle(eoFill: true))

        case .cursor:
            ctx.fill(VGOfficialBrandPaths.cursor, with: shading, style: FillStyle(eoFill: true))

        case .copilot:
            ctx.fill(VGOfficialBrandPaths.copilot, with: shading, style: FillStyle(eoFill: true))

        case .stepfun:
            ctx.fill(VGOfficialBrandPaths.stepfun, with: shading, style: FillStyle(eoFill: true))

        case .lmStudio:
            let paths = VGOfficialBrandPaths.lmStudio
            ctx.drawLayer { layer in
                layer.opacity = 0.35
                layer.fill(paths[0], with: shading, style: FillStyle(eoFill: true))
            }
            ctx.fill(paths[1], with: shading, style: FillStyle(eoFill: true))

        case .localModel, .generic:
            break
        }
    }
}
