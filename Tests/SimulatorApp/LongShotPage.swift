// A long page for Long Shot to capture in the iOS Simulator (Tests/SimulatorTests): the same content every time
// (headlines, paragraphs, pictures, blank gaps, an ad that changes when told to), under a large-title navigation bar
// that collapses as it scrolls, over a floating tab bar with an ad pinned above it. The test drives it with Darwin
// notifications, posted with `xcrun simctl spawn <device> notifyutil -p <name>`:
//
//   local.devicesquad.scroll  scrolls down by about a third of the screen (now and then nearer half), as a swipe would
//   local.devicesquad.top     scrolls back to the top, as a tap on the status bar does
//   local.devicesquad.reload  jumps back to the top at once, as a web page that reloads does
//   local.devicesquad.change  changes the ad in the page, as an ad that rotates does
//   local.devicesquad.bottom  jumps to the end of the page (for the test's reference screenshot of the bottom)
//
// Once it's laid out it writes, in its Documents folder: reference-A.png and reference-B.png (the page's content
// drawn whole at the screen's scale, with each ad), and page.json (where the content sits on the screen and where the
// ad is in it, in pixels). It builds without Xcode's project files: Tests/SimulatorApp/build.sh.
import UIKit
import UserNotifications

@main
final class AppDelegate: UIResponder, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // `xcrun simctl push` needs the app allowed to notify, and nothing can tap Allow on the Simulator: provisional
        // authorization is granted without asking. Banners show while the app is open (below).
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound, .provisional]) { granted, error in
            Log.write("notifications: \(granted) \(error.map { "\($0)" } ?? "")")
        }
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Default", sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        Log.write("banner: \(notification.request.content.title)")
        done([.banner, .list])
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        let page = PageController()
        let nav = UINavigationController(rootViewController: page)
        nav.navigationBar.prefersLargeTitles = true
        nav.tabBarItem = UITabBarItem(title: "Today", image: UIImage(systemName: "newspaper"), tag: 0)
        let saved = UIViewController()
        saved.view.backgroundColor = .white
        saved.tabBarItem = UITabBarItem(title: "Saved", image: UIImage(systemName: "bookmark"), tag: 1)
        let tabs = UITabBarController()
        tabs.viewControllers = [nav, saved]
        window.rootViewController = tabs
        window.makeKeyAndVisible()
        self.window = window
    }
}

/// What the app did, for looking into a test that went wrong: Documents/log.txt.
enum Log {
    static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("log.txt")

    static func write(_ line: String) {
        let text = "\(Date().timeIntervalSince1970) \(line)\n"
        if let file = try? FileHandle(forWritingTo: url) {
            file.seekToEndOfFile()
            file.write(Data(text.utf8))
            try? file.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }
}

/// Darwin notifications, by name, handled on the main thread.
enum Darwin {
    nonisolated(unsafe) static var handlers: [String: () -> Void] = [:]

    static func observe(_ name: String, _ action: @escaping () -> Void) {
        handlers[name] = action
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, name, _, _ in
            guard let name = name?.rawValue as String? else { return }
            DispatchQueue.main.async {
                Log.write(name)
                Darwin.handlers[name]?()
            }
        }, name as CFString, nil, .deliverImmediately)
    }
}

/// Numbers that are the same every run, from a seed.
struct Seeded {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
        range.lowerBound + Int(next() % UInt64(range.count))
    }

    mutating func unit() -> Double { Double(next() % 1_000_000) / 1_000_000 }
}

final class PageController: UIViewController, UIScrollViewDelegate {
    private let scroll = UIScrollView()
    private let content = UIView()
    private let ad = Panel()
    private let adLabel = UILabel()
    private let pinned = UILabel()
    private var adState = 0
    /// How far down the page sits at the top, the large title showing: where `top` and `reload` go back to.
    private var restingOffset: CGFloat?
    /// How far each scroll goes: from the `-seed` launch argument, so a run can be repeated.
    private var steps = Seeded(state: UInt64(max(0, UserDefaults.standard.integer(forKey: "seed"))))
    private var wroteReference = false
    static let pinnedHeight: CGFloat = 44

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Long Shot"
        view.backgroundColor = .white
        scroll.backgroundColor = .white
        scroll.delegate = self
        scroll.contentInsetAdjustmentBehavior = .automatic
        view.addSubview(scroll)
        content.backgroundColor = .white
        scroll.addSubview(content)
        buildPage()

        pinned.text = "PINNED AD  ·  Tap for 20% off"
        pinned.textAlignment = .center
        pinned.font = .systemFont(ofSize: 15, weight: .semibold)
        pinned.textColor = .white
        pinned.backgroundColor = UIColor(red: 0.85, green: 0.35, blue: 0.1, alpha: 1)
        view.addSubview(pinned)
        // The page stops above the pinned ad, so its end can be scrolled into view.
        additionalSafeAreaInsets.bottom = Self.pinnedHeight + 8

        Darwin.observe("local.devicesquad.scroll") { [weak self] in self?.scrollDown() }
        Darwin.observe("local.devicesquad.top") { [weak self] in self?.goToTop(animated: true) }
        Darwin.observe("local.devicesquad.reload") { [weak self] in self?.goToTop(animated: false) }
        Darwin.observe("local.devicesquad.change") { [weak self] in self?.changeAd() }
        Darwin.observe("local.devicesquad.bottom") { [weak self] in self?.goToBottom() }
    }

    // MARK: The page

    private var blocks: [(view: UIView, height: (CGFloat) -> CGFloat, gapAfter: CGFloat)] = []

    private static let words = """
        city council budget river bridge opens after years of delay market rally tech shares climb storm warning \
        coast evacuations ordered local team wins title in overtime thriller new study links sleep and memory \
        museum unveils lost painting school board votes on later start times train line extension approved \
        farmers brace for early frost startup raises funding for battery plant mayor announces summer festival
        """.split(separator: " ").map(String.init)

    private func sentence(_ random: inout Seeded, words count: Int) -> String {
        var out = (0..<count).map { _ in Self.words[random.int(0...(Self.words.count - 1))] }
        out[0] = out[0].prefix(1).uppercased() + out[0].dropFirst()
        return out.joined(separator: " ")
    }

    private func buildPage() {
        var random = Seeded(state: 2026)
        for section in 0..<12 {
            let headline = UILabel()
            headline.numberOfLines = 0
            headline.font = .systemFont(ofSize: 24, weight: .bold)
            headline.textColor = .black
            headline.text = "\(section + 1). " + sentence(&random, words: random.int(4...9))
            add(headline, gapAfter: 10)

            let body = UILabel()
            body.numberOfLines = 0
            body.font = .systemFont(ofSize: 17)
            body.textColor = UIColor(white: 0.2, alpha: 1)
            body.text = (0..<random.int(2...4)).map { _ in sentence(&random, words: random.int(8...14)) + "." }
                .joined(separator: " ")
            add(body, gapAfter: CGFloat(random.int(16...28)))

            if section % 2 == 0 {
                let picture = Picture(seed: section)
                add(picture, height: { ($0 * 0.56).rounded() }, gapAfter: CGFloat(random.int(30...70)))
            } else {
                // A row of thumbnails with captions, like a list of stories.
                for row in 0..<2 {
                    let line = UIView()
                    let thumb = Picture(seed: section * 10 + row)
                    thumb.frame = CGRect(x: 0, y: 0, width: 72, height: 72)
                    line.addSubview(thumb)
                    let caption = UILabel()
                    caption.numberOfLines = 3
                    caption.font = .systemFont(ofSize: 15, weight: .medium)
                    caption.textColor = UIColor(white: 0.15, alpha: 1)
                    caption.text = sentence(&random, words: random.int(6...11))
                    caption.tag = 1
                    line.addSubview(caption)
                    add(line, height: { _ in 72 }, gapAfter: 14)
                }
                blocks[blocks.count - 1].gapAfter = CGFloat(random.int(30...60))
            }

            if section == 3 {
                adLabel.textAlignment = .center
                adLabel.numberOfLines = 2
                adLabel.font = .systemFont(ofSize: 20, weight: .heavy)
                ad.addSubview(adLabel)
                showAd()
                add(ad, height: { _ in 110 }, gapAfter: 40)
            }
        }
        let end = UILabel()
        end.text = "— The end —"
        end.textAlignment = .center
        end.font = .italicSystemFont(ofSize: 15)
        end.textColor = .gray
        add(end, gapAfter: 24)
    }

    private func add(_ view: UIView, height: ((CGFloat) -> CGFloat)? = nil, gapAfter: CGFloat) {
        content.addSubview(view)
        let measure = height ?? { width in view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height.rounded(.up) }
        blocks.append((view, measure, gapAfter))
    }

    private func showAd() {
        let (text, background, ink): (String, UIColor, UIColor) = adState % 2 == 0
            ? ("AD · Brand A\nThe sofa you deserve", UIColor(red: 0.1, green: 0.45, blue: 0.3, alpha: 1), .white)
            : ("AD · Brand B\nFly anywhere this winter", UIColor(red: 0.95, green: 0.8, blue: 0.2, alpha: 1), .black)
        ad.color = background
        adLabel.text = text
        adLabel.textColor = ink
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let margin: CGFloat = 16, width = view.bounds.width - margin * 2
        var y: CGFloat = 12
        for block in blocks {
            let height = block.height(width)
            block.view.frame = CGRect(x: margin, y: y, width: width, height: height)
            if let caption = block.view.viewWithTag(1) {
                caption.frame = CGRect(x: 84, y: 0, width: width - 84, height: height)
            }
            y += height + block.gapAfter
        }
        adLabel.frame = ad.bounds
        content.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: y.rounded(.up))
        scroll.contentSize = content.frame.size
        // Just below the safe area, which stops above it (additionalSafeAreaInsets), clear of the tab bar.
        let safeBottom = view.bounds.height - view.safeAreaInsets.bottom
        pinned.frame = CGRect(x: margin, y: safeBottom + 4, width: width, height: Self.pinnedHeight - 4)
        pinned.layer.cornerRadius = 8
        pinned.clipsToBounds = true
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.writeReference() }
    }

    // MARK: What the test reads

    private func writeReference() {
        guard !wroteReference, let window = view.window else { return }
        wroteReference = true
        restingOffset = scroll.contentOffset.y
        let scale = window.screen.scale
        let documents = Log.url.deletingLastPathComponent()
        let saved = adState
        for (state, name) in [(0, "A"), (1, "B")] {
            adState = state
            showAd()
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.preferredRange = .standard
            format.opaque = true
            let image = UIGraphicsImageRenderer(bounds: content.bounds, format: format).image { context in
                content.layer.render(in: context.cgContext)
            }
            try? image.pngData()?.write(to: documents.appendingPathComponent("reference-\(name).png"))
        }
        adState = saved
        showAd()
        // Where the content's top is on the screen at the top of the page, and its bottom at the end of it.
        let top = content.convert(CGPoint.zero, to: window).y
        let info: [String: Any] = [
            "scale": scale,
            "screen": [window.bounds.width * scale, window.bounds.height * scale],
            "contentTop": top * scale,
            "contentBottomAtEnd": (scroll.frame.maxY - scroll.adjustedContentInset.bottom) * scale,
            "contentHeight": content.bounds.height * scale,
            "ad": [ad.frame.minY * scale, ad.frame.maxY * scale],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: documents.appendingPathComponent("page.json"))
        }
        Log.write("ready \(info)")
    }

    // MARK: What the test asks for

    private var maxOffset: CGFloat {
        scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
    }

    private func scrollDown() {
        // About a third of the screen, a little more or less each time, and now and then nearer half: swipes of the
        // same length don't scroll a page the same distance.
        let screen = scroll.bounds.height
        let share = steps.int(1...6) == 6 ? 0.45 : 0.30 + steps.unit() * 0.08
        let to = min(maxOffset, scroll.contentOffset.y + (screen * share).rounded())
        Log.write("scroll by \(share) to \(to)")
        scroll.setContentOffset(CGPoint(x: 0, y: to), animated: true)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        // A swipe shows the scroll bar, and it stays a moment after: it's in the screenshots.
        scroll.flashScrollIndicators()
    }

    private func goToTop(animated: Bool) {
        let top = restingOffset ?? -scroll.adjustedContentInset.top
        Log.write("top from \(scroll.contentOffset.y) to \(top), inset \(scroll.adjustedContentInset.top)")
        scroll.setContentOffset(CGPoint(x: 0, y: top), animated: animated)
        if !animated { settle() }
    }

    /// Jumped to the top with the large title folded away, the page can end up pulled down past its top (the title
    /// unfolds into a larger inset than it was): put it where it rests.
    private func settle() {
        view.layoutIfNeeded()
        Log.write("settle at \(scroll.contentOffset.y), inset \(scroll.adjustedContentInset.top)")
        if scroll.contentOffset.y != -scroll.adjustedContentInset.top {
            scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        }
    }

    private func goToBottom() {
        scroll.setContentOffset(CGPoint(x: 0, y: maxOffset), animated: false)
    }

    private func changeAd() {
        adState += 1
        showAd()
    }
}

/// A made-up photo: a gradient with circles on it, the same for the same seed. Drawn, not a bitmap scaled to fit:
/// the screen and the reference picture would scale a bitmap differently.
final class Picture: UIView {
    private let seed: Int

    init(seed: Int) {
        self.seed = seed
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        var random = Seeded(state: UInt64(seed + 1) &* 7919)
        let size = bounds.size
        func color() -> CGColor {
            UIColor(hue: random.unit(), saturation: 0.4 + random.unit() * 0.5, brightness: 0.35 + random.unit() * 0.6,
                    alpha: 1).cgColor
        }
        let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [color(), color()] as CFArray,
                                  locations: [0, 1])!
        c.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
        for _ in 0..<6 {
            c.setFillColor(color())
            let r = CGFloat(random.int(10...50)) * size.height / 168
            c.fillEllipse(in: CGRect(x: CGFloat(random.int(0...300)) * size.width / 300 - r,
                                     y: CGFloat(random.int(0...168)) * size.height / 168 - r, width: r * 2, height: r * 2))
        }
    }
}

/// A rounded box of colour, drawn (not a layer's rounded corners, which the screen and the reference picture would
/// smooth differently).
final class Panel: UIView {
    var color: UIColor = .gray { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .white
        contentMode = .redraw
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        color.setFill()
        UIBezierPath(roundedRect: bounds, cornerRadius: 12).fill()
    }
}
