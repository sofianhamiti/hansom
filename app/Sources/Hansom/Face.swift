import Combine
import SwiftUI

/// The face of the app icon, with a mood for what Hansom is doing.
struct Face: View {
    enum Mood { case waiting, working, paused, done, sorry, asking }
    let mood: Mood
    var size = 24.0, calls = 0
    /// The microphone is on, and how loud the voice is.
    var hears = false
    var level: Voice.Level?
    @Environment(\.accessibilityReduceMotion) private var still
    @StateObject private var now = Now()

    private static let dark = Color(red: 0.14, green: 0.08, blue: 0.07)
    static let amberColor = NSColor(srgbRed: 0.97, green: 0.66, blue: 0.23, alpha: 1)
    static let amber = Gradient(colors: [Color(nsColor: amberColor), Color(red: 0.92, green: 0.54, blue: 0.12)])

    var body: some View {
        TimelineView(.animation(minimumInterval: now.calm && [.waiting, .asking].contains(mood) ? 1 / 8 : 1 / 30, paused: !now.shown || still || [.paused, .done, .sorry].contains(mood))) { t in
            Canvas { canvas, _ in draw(&canvas, still ? 1 : t.date.timeIntervalSinceReferenceDate) }
        }
        .frame(width: size, height: size).background(LinearGradient(gradient: Self.amber, startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: size * 0.2245)).background(Place(now: now))
        .background { ZStack { if hears, !still { ripples.transition(.opacity) } }.animation(.easeOut(duration: 0.1), value: hears) }
        // Glad that it is done: it crouches, jumps and lands.
        .keyframeAnimator(initialValue: Hop(), trigger: now.hops) { face, hop in
            face.scaleEffect(x: 2 - hop.tall, y: hop.tall, anchor: .bottom).offset(y: -hop.up * size)
        } keyframes: { _ in
            KeyframeTrack(\.tall) { CubicKeyframe(0.86, duration: 0.12); CubicKeyframe(1.1, duration: 0.12); CubicKeyframe(0.92, duration: 0.18); SpringKeyframe(1, duration: 0.3) }
            KeyframeTrack(\.up) { LinearKeyframe(0, duration: 0.12); CubicKeyframe(0.22, duration: 0.14); CubicKeyframe(0, duration: 0.14) }
        }
        // Called: it jumps in from below, a little too high, and settles.
        .keyframeAnimator(initialValue: Hop(), trigger: still ? 0 : calls) { face, hop in
            face.scaleEffect(x: 2 - hop.tall, y: hop.tall, anchor: .bottom).rotationEffect(.degrees(hop.tilt), anchor: .bottom).offset(y: -hop.up * size)
        } keyframes: { _ in
            KeyframeTrack(\.up) { MoveKeyframe(-1.7); CubicKeyframe(0.3, duration: 0.22); CubicKeyframe(0, duration: 0.13) }
            KeyframeTrack(\.tall) { MoveKeyframe(1.18); LinearKeyframe(1.12, duration: 0.22); CubicKeyframe(0.84, duration: 0.15); SpringKeyframe(1, duration: 0.35, spring: .bouncy) }
            KeyframeTrack(\.tilt) { MoveKeyframe(-14); CubicKeyframe(9, duration: 0.24); CubicKeyframe(-5, duration: 0.14); SpringKeyframe(0, duration: 0.3, spring: .bouncy) }
        }
        .onChange(of: mood, initial: true) { if mood == .done, !still { now.hops += 1 } }
        .accessibilityHidden(true)
    }

    /// Rings that leave him while he listens, stronger with a louder voice.
    private var ripples: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !now.shown)) { t in
            Canvas { canvas, box in
                let loud = now.hear(level?.now ?? 0)
                for n in 0..<3 {
                    let way = (t.date.timeIntervalSinceReferenceDate * 0.7 + Double(n) / 3).truncatingRemainder(dividingBy: 1), side = size * (0.96 + 0.6 * way)
                    let ring = Path(roundedRect: CGRect(x: (box.width - side) / 2, y: (box.height - side) / 2, width: side, height: side), cornerRadius: size * (0.22 + 0.2 * way))
                    canvas.stroke(ring, with: .color(Self.amber.stops[0].color.opacity((1 - way) * (0.7 + 0.3 * loud))), lineWidth: size * (0.11 - 0.04 * way))
                }
            }.padding(-size * 0.35)
        }
    }

    /// A view, so that it knows where on the screen the face is, and if it can be seen: one that nobody sees stands still.
    private final class Now: NSView, ObservableObject {
        @Published var hops = 0
        @Published var shown = false
        /// The pointer rests: fewer pictures do, and a blink is still seen.
        @Published var calm = false
        private var last = CGPoint.zero, movedAt = 0.0
        private var watching: AnyCancellable?
        private var eyes = CGPoint(x: 4.6, y: -5.2), loud = 0.0

        /// Quick to rise and slower to fall, or it would tremble.
        func hear(_ level: Float) -> Double {
            loud += (Double(level) - loud) * (Double(level) > loud ? 0.5 : 0.2)
            return loud
        }

        override func viewDidMoveToWindow() {
            watching = NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification, object: window).map { _ in }.prepend(())
                .receive(on: DispatchQueue.main).sink { [weak self] in self?.shown = self?.window?.occlusionState.contains(.visible) == true }
        }

        /// Towards the pointer, a little behind it. Only where the pointer is now: nothing is kept.
        func follow() -> CGPoint {
            guard let window else { return eyes }
            let me = window.convertPoint(toScreen: convert(CGPoint(x: bounds.midX, y: bounds.midY), to: nil)), pointer = NSEvent.mouseLocation, time = Hansom.now()
            if pointer != last { (last, movedAt) = (pointer, time) }
            let rests = time > movedAt + 2
            if rests != calm { DispatchQueue.main.async { self.calm = rests } }  // not while it draws
            let (x, y) = (pointer.x - me.x, me.y - pointer.y), far = max(hypot(x, y), 1), reach = 7 * min(1, far / 80)
            eyes.x += (x / far * reach - eyes.x) * 0.3
            eyes.y += (y / far * reach - eyes.y) * 0.3
            return eyes
        }
    }

    private struct Place: NSViewRepresentable {
        let now: Now
        func makeNSView(context: Context) -> Now { now }
        func updateNSView(_ view: Now, context: Context) {}
    }

    private struct Hop { var tall = 1.0, up = 0.0, tilt = 0.0 }

    /// Where the eyes look while it works: they jump to a new place and rest there.
    private static func look(_ time: Double) -> CGPoint {
        let places = [CGPoint(x: -7, y: 3.5), CGPoint(x: 6.5, y: 4.5), CGPoint(x: 0, y: 6), CGPoint(x: 7, y: -1), CGPoint(x: -5.5, y: 5.5)]
        let turn = time / 1.5, n = Int(turn), part = min(1, (turn - Double(n)) * 1.5 / 0.16), eased = part * part * (3 - 2 * part)
        let from = places[n % places.count], to = places[(n + 1) % places.count]
        return CGPoint(x: from.x + (to.x - from.x) * eased, y: from.y + (to.y - from.y) * eased)
    }

    /// In a box of 100 by 100, as the icon is drawn.
    private func draw(_ canvas: inout GraphicsContext, _ time: Double) {
        let scale = size * 0.72 / 100
        canvas.translateBy(x: size * 0.14, y: size * 0.14)
        canvas.scaleBy(x: scale, y: scale)
        let line = StrokeStyle(lineWidth: 8, lineCap: .round)
        // Nobody has touched this Mac for a minute.
        let asleep = mood == .waiting && !still && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) > 60
        let look = switch mood {
        case .working: Self.look(time)
        case .sorry: CGPoint(x: 0, y: 5.5)
        case .asking: CGPoint(x: 0, y: -4)
        default: still ? CGPoint(x: 4.6, y: -5.2) : now.follow()
        }
        for x in [33.0, 67] {
            switch mood {
            case .waiting where asleep:
                canvas.stroke(Path { $0.move(to: CGPoint(x: x - 12, y: 31)); $0.addQuadCurve(to: CGPoint(x: x + 12, y: 31), control: CGPoint(x: x, y: 45)) }, with: .color(Self.dark), style: line)
            case .paused:
                canvas.stroke(Path { $0.move(to: CGPoint(x: x - 12, y: 32)); $0.addLine(to: CGPoint(x: x + 12, y: 32)) }, with: .color(Self.dark), style: line)
            case .done:
                canvas.stroke(Path { $0.move(to: CGPoint(x: x - 13, y: 37)); $0.addQuadCurve(to: CGPoint(x: x + 13, y: 37), control: CGPoint(x: x, y: 18)) }, with: .color(Self.dark), style: line)
            case .waiting, .working, .sorry, .asking:
                let blinks = [.waiting, .working, .asking].contains(mood) && time.truncatingRemainder(dividingBy: 4.5) < 0.13
                let wide = 14.5, tall = blinks ? 2.5 : wide
                canvas.fill(Path(ellipseIn: CGRect(x: x - wide, y: 31 - tall, width: 2 * wide, height: 2 * tall)), with: .color(Self.dark))
                if mood == .sorry {
                    let inner = x < 50 ? 1.0 : -1
                    canvas.stroke(Path { $0.move(to: CGPoint(x: x - inner * 13, y: 12)); $0.addLine(to: CGPoint(x: x + inner * 9, y: 4)) }, with: .color(Self.dark), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                }
                if mood == .asking, x > 50 {
                    canvas.stroke(Path { $0.move(to: CGPoint(x: x - 11, y: 8)); $0.addQuadCurve(to: CGPoint(x: x + 14, y: 7), control: CGPoint(x: x + 2, y: -7)) }, with: .color(Self.dark), style: StrokeStyle(lineWidth: 6, lineCap: .round))
                }
                if !blinks { canvas.fill(Path(ellipseIn: CGRect(x: x + look.x - 5.2, y: 31 + look.y - 5.2, width: 10.4, height: 10.4)), with: .color(.white)) }
            }
        }
        let apart = still ? 0 : mood == .working ? 0.75 * (1 - cos(time * 5)) : asleep ? 0.3 * (1 - cos(time * 1.5)) : 0  // asleep it breathes
        canvas.fill(Path(bowTie(apart)).applying(CGAffineTransform(translationX: 50, y: 74).scaledBy(x: 4.2, y: 4.2).translatedBy(x: -10, y: -9)), with: .color(.white))
    }
}
