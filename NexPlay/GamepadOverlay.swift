import UIKit

// Touch handling ideas (press on touch-down, eight sectors for sticks, shared-key refcount in the player's KeyRouter)
// follow Empo's ControlTouchCapture.swift and GameControls.swift.
// Empo, Copyright (C) 2026 Mateo M., https://github.com/mateo-m/empo-app (GPL-3.0-only with additional terms).
// The look and the edit mode (dashed yellow frames with move arrows, green add and orange reset buttons, a red
// delete badge and a resize grip on the selected control, a full Edit Button page) follow RPGPlayer's screenshots;
// the code is NexPlay's own.

enum PadStyle {
    static let editYellow = UIColor(red: 0.98, green: 0.8, blue: 0.12, alpha: 1)

    static func color(_ raw: String?) -> UIColor? {
        guard let raw, let tint = ControlColor(rawValue: raw) else { return nil }
        let rgb = tint.rgb
        return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }
}

/// One on-screen control: a button, a D-pad or a joystick. Each control handles its own touches,
/// so several fingers can press several controls at once.
final class ControlView: UIView {
    private(set) var item: ControlItem
    var onKey: ((PadKey, Bool) -> Void)?
    var onAction: ((ControlAction, Bool) -> Void)?
    var onPress: (() -> Void)?
    var isEditing = false {
        didSet {
            if isEditing { release() }
            updateLook()
        }
    }
    var isSelected = false {
        didSet { updateLook() }
    }

    private let label = UILabel()
    private let icon = UIImageView()
    /// 11.1.0: the picture of the control (PadSkin.swift): plate, D-pad cross, stick, glow.
    private let art = PadArtView()
    private let dash = CAShapeLayer()
    private let moveIcon = UIImageView()
    private var pressed = false
    private var activeDirections: Set<Int> = []
    private var trackedTouch: UITouch?
    /// 11.1.0 Slide Between Buttons: the button this finger moved on to.
    private weak var slid: ControlView?
    /// Finds the button under a point of the overlay; nil when sliding is off.
    var buttonAt: ((CGPoint) -> ControlView?)?

    init(item: ControlItem) {
        self.item = item
        super.init(frame: .zero)
        isMultipleTouchEnabled = false
        isAccessibilityElement = true
        addSubview(art)

        label.textColor = .white
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.4
        label.isUserInteractionEnabled = false
        addSubview(label)
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        addSubview(icon)

        dash.fillColor = UIColor(red: 0.98, green: 0.8, blue: 0.12, alpha: 0.07).cgColor
        dash.strokeColor = PadStyle.editYellow.cgColor
        dash.lineWidth = 3
        dash.lineDashPattern = [10, 7]
        dash.isHidden = true
        layer.addSublayer(dash)
        moveIcon.image = UIImage(systemName: "arrow.up.and.down.and.arrow.left.and.right",
                                 withConfiguration: UIImage.SymbolConfiguration(weight: .heavy))
        moveIcon.tintColor = PadStyle.editYellow
        moveIcon.contentMode = .scaleAspectFit
        moveIcon.isHidden = true
        moveIcon.isUserInteractionEnabled = false
        addSubview(moveIcon)
        apply(item)
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ newItem: ControlItem) {
        item = newItem
        let symbol = item.symbolName
        label.text = item.action.isDirectional || symbol != nil ? "" : item.displayLabel
        icon.image = symbol.flatMap { UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(weight: .bold)) }
        accessibilityLabel = item.action.isDirectional || symbol != nil ? item.action.title : item.displayLabel
        alpha = CGFloat(item.opacity)
        isHidden = item.hidden
        art.set(kind: item.action == .dpad ? .dpad : (item.action == .joystick ? .stick : .button), skin: PadSkin.current,
                tint: PadStyle.color(item.color))
        label.textColor = art.ink
        icon.tintColor = art.ink
        updateLook()
        setNeedsLayout()
    }

    private func updateLook() {
        let editingFrame = isEditing && !isSelected
        dash.isHidden = !editingFrame
        moveIcon.isHidden = !editingFrame
        label.alpha = editingFrame ? 0.45 : 1
        icon.alpha = label.alpha
        art.alpha = editingFrame ? 0.6 : 1
        art.setPressed(pressed)
        art.setSelected(isEditing && isSelected)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let side = bounds.width
        art.frame = bounds
        label.frame = bounds.insetBy(dx: side * 0.12, dy: side * 0.12)
        label.font = NexFont.ui(max(12, min(26, side * 0.3)))
        icon.frame = bounds.insetBy(dx: side * 0.3, dy: side * 0.3)
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        if trackedTouch == nil { art.moveKnob(to: nil) }
        let inset: CGFloat = -6
        dash.frame = bounds
        dash.path = UIBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), cornerRadius: side * 0.28).cgPath
        let mark = side * 0.36
        moveIcon.frame = CGRect(x: c.x - mark / 2, y: c.y - mark / 2, width: mark, height: mark)
    }

    /// 11.1.0: small buttons take touches a little outside their picture (up to a 56-point square).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let grow = isEditing || item.action.isDirectional ? 0 : min(12, max(0, (56 - bounds.width) / 2))
        return bounds.insetBy(dx: -grow, dy: -grow).contains(point)
    }

    // MARK: - Play touches

    /// True while a finger holds this control.
    var isTracking: Bool { trackedTouch != nil }

    /// A floating stick or D-pad (8.20.0).
    var isFloating: Bool { item.action.isDirectional && item.floating == true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isEditing, let touch = touches.first else { return }
        trackedTouch = touch
        if isFloating, let parent = superview {
            // The stick jumps under the thumb (its home stays the layout's position).
            let point = touch.location(in: parent)
            let home = CGPoint(x: frame.midX - transform.tx, y: frame.midY - transform.ty)
            transform = CGAffineTransform(translationX: point.x - home.x, y: point.y - home.y)
        }
        if item.action.isDirectional {
            updateDirections(touch.location(in: self))
        } else {
            setPressed(true)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !isEditing, let touch = trackedTouch, touches.contains(touch) else { return }
        if item.action.isDirectional {
            updateDirections(touch.location(in: self))
        } else if let buttonAt, let parent = superview {
            slide(to: buttonAt(touch.location(in: parent)))
        }
    }

    /// The thumb rolled off this button: it lets go, and the one under the thumb is pressed. Between two buttons the
    /// last one stays down.
    private func slide(to target: ControlView?) {
        let current = slid ?? self
        guard let target, target !== current, !target.isTracking || target === self else { return }
        current.setPressed(false)
        target.setPressed(true)
        slid = target === self ? nil : target
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = trackedTouch, touches.contains(touch) else { return }
        release()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        release()
    }

    func release() {
        trackedTouch = nil
        slid?.setPressed(false)
        slid = nil
        if item.action.isDirectional {
            updateDirections(nil)
            UIView.animate(withDuration: 0.12) {
                if self.isFloating { self.transform = .identity }
                self.setNeedsLayout()
                self.layoutIfNeeded()
            }
        } else {
            setPressed(false)
        }
    }

    private func setPressed(_ value: Bool) {
        guard value != pressed else { return }
        pressed = value
        updateLook()
        UIView.animate(withDuration: 0.08) {
            self.transform = value ? CGAffineTransform(scaleX: 0.93, y: 0.93) : .identity
        }
        if value { onPress?() }
        if let key = item.padKey {
            onKey?(key, value)
        } else if item.action.isAppAction {
            onAction?(item.action, value)
        }
    }

    /// Eight sectors (or four) around the center, with a dead zone in the middle.
    private func updateDirections(_ point: CGPoint?) {
        var want = Set<Int>()
        if let p = point {
            let dx = p.x - bounds.midX
            let dy = p.y - bounds.midY
            let distance = hypot(dx, dy)
            if item.action == .joystick {
                let limit = bounds.width * 0.36
                let scale = distance > limit && distance > 0 ? limit / distance : 1
                art.moveKnob(to: CGPoint(x: bounds.midX + dx * scale, y: bounds.midY + dy * scale))
            }
            if distance > bounds.width * 0.12 {
                let angle = atan2(-dy, dx)
                let eight = item.eightWay ?? true
                let step = eight ? Double.pi / 4 : Double.pi / 2
                var sector = Int((Double(angle) / step).rounded())
                let count = eight ? 8 : 4
                sector = ((sector % count) + count) % count
                let index = eight ? sector : sector * 2
                // 0 right, 1 up-right, 2 up, 3 up-left, 4 left, 5 down-left, 6 down, 7 down-right
                switch index {
                case 0: want = [39]
                case 1: want = [39, 38]
                case 2: want = [38]
                case 3: want = [37, 38]
                case 4: want = [37]
                case 5: want = [37, 40]
                case 6: want = [40]
                default: want = [39, 40]
                }
            }
        }
        let keys = item.directionKeys
        if !want.isEmpty && activeDirections.isEmpty { onPress?() }
        for code in activeDirections.subtracting(want) { if let k = keys[code] { onKey?(k, false) } }
        for code in want.subtracting(activeDirections) { if let k = keys[code] { onKey?(k, true) } }
        activeDirections = want
        art.setDirections(want)
    }
}

/// Transparent layer over the game with the on-screen controls. Touches outside the controls reach the game.
/// Layouts come from a `LayoutProfile`; portrait and landscape have their own lists.
///
/// Edit mode: every control shows a dashed yellow frame with move arrows; drag to move. Tap one to select it (red
/// delete badge, resize grip), tap it again to open the Edit Button page. The green + adds a control, the orange
/// arrow resets the layout. The control bar's check mark (in the player) ends editing and saves.
final class GamepadOverlayView: UIView {
    var onKey: ((PadKey, Bool) -> Void)?
    var onAction: ((ControlAction, Bool) -> Void)?
    /// Called with the edited profile when editing ends with saving.
    var onSave: ((LayoutProfile) -> Void)?
    /// Called when the user resets the layout in edit mode; returns the profile to show.
    var onReset: (() -> LayoutProfile)?
    var onEditingChanged: ((Bool) -> Void)?
    /// Opens the Edit Button page for a control; the completion gets the changed control, or nil to delete it.
    var onEditItem: ((ControlItem, @escaping (ControlItem?) -> Void) -> Void)?
    /// Asks the player to confirm the reset (shows an alert); the closure resets.
    var onConfirmReset: ((@escaping () -> Void) -> Void)?
    /// 7.3.0: the layout for a preset, ready to show (global pad size applied).
    var onPreset: ((LayoutPreset) -> LayoutProfile)?
    /// 8.2.1: Add > Extras opens the game's Extras sheet.
    var onExtras: (() -> Void)?

    private(set) var profile: LayoutProfile = .builtIn
    private var views: [UUID: ControlView] = [:]
    private var shownLandscape: Bool?
    private var haptic: UIImpactFeedbackGenerator?
    private let selection = UISelectionFeedbackGenerator()

    // Edit mode
    private(set) var isEditing = false
    private var selectedID: UUID?
    private var startProfile: LayoutProfile?
    private let addButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    /// 11.1.0
    private let undoButton = UIButton(type: .system)
    private let copyButton = UIButton(type: .system)
    private let guides = CAShapeLayer()
    private var undoStack: [LayoutProfile] = []
    private let deleteBadge = UIButton(type: .system)
    private let resizeGrip = UIButton(type: .system)
    private let hint = UILabel()
    private var resizeStart: Double = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        buildEditChrome()
        configureHaptics()
        NotificationCenter.default.addObserver(self, selector: #selector(padLookChanged), name: PadSkin.changed, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func padLookChanged() { if !isEditing { skinChanged() } }

    func configureHaptics() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: SettingsKey.hapticsEnabled) else {
            haptic = nil
            return
        }
        let style: UIImpactFeedbackGenerator.FeedbackStyle
        switch defaults.integer(forKey: SettingsKey.hapticStrength) {
        case 0: style = .light
        case 2: style = .heavy
        default: style = .medium
        }
        haptic = UIImpactFeedbackGenerator(style: style)
        haptic?.prepare()
    }

    private var isLandscape: Bool { bounds.width > bounds.height }

    private var area: CGRect { bounds.inset(by: safeAreaInsets) }

    /// 11.1.0: a look picked in the in-game menu shows at once.
    func skinChanged() {
        shownLandscape = nil
        setNeedsLayout()
    }

    func setProfile(_ newProfile: LayoutProfile) {
        profile = newProfile
        shownLandscape = nil
        setNeedsLayout()
    }

    private var currentItems: [ControlItem] {
        profile.items(landscape: isLandscape)
    }

    /// Rebuilds the control views for the current orientation.
    private func rebuild() {
        releaseAll()
        views.values.forEach { $0.removeFromSuperview() }
        views = [:]
        for item in currentItems {
            let control = ControlView(item: item)
            control.onKey = { [weak self] key, down in self?.onKey?(key, down) }
            control.onAction = { [weak self] action, down in self?.onAction?(action, down) }
            control.onPress = { [weak self] in self?.haptic?.impactOccurred() }
            if !isEditing && UserDefaults.standard.bool(forKey: SettingsKey.padSlide) {
                control.buttonAt = { [weak self] point in self?.button(at: point) }
            }
            control.isEditing = isEditing
            control.isSelected = item.id == selectedID
            if isEditing { addEditGestures(to: control) }
            insertSubview(control, belowSubview: hint)
            views[item.id] = control
        }
        bringEditChromeToFront()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if shownLandscape != isLandscape {
            shownLandscape = isLandscape
            selectedID = nil
            rebuild()
        }
        let rect = area
        for item in currentItems {
            guard let control = views[item.id] else { continue }
            let size = CGFloat(item.size)
            let transform = control.transform
            control.transform = .identity
            let center = PadPlacement.point(x: item.x, y: item.y, in: rect)
            control.frame = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
            control.transform = transform
        }
        layoutEditChrome()
    }

    /// The visible plain button at a point (Slide Between Buttons).
    private func button(at point: CGPoint) -> ControlView? {
        views.values.first { !$0.isHidden && !$0.item.action.isDirectional && $0.frame.contains(point) }
    }

    func releaseAll() {
        views.values.forEach { $0.release() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let view = super.hitTest(point, with: event)
        if isEditing { return view }
        if view === self, let floating = floatingControl(at: point) { return floating }
        return view === self ? nil : view
    }

    /// 8.20.0: the free floating stick whose zone holds `point`: the lower 65% of the screen, on the stick's side
    /// (left or right half). Touches elsewhere still reach the game.
    private func floatingControl(at point: CGPoint) -> ControlView? {
        let rect = area
        guard point.y > rect.minY + rect.height * 0.35 else { return nil }
        for control in views.values where control.isFloating && !control.isHidden && !control.isTracking {
            let homeX = control.frame.midX - control.transform.tx
            let leftSide = homeX < rect.midX
            if (point.x < rect.midX) == leftSide { return control }
        }
        return nil
    }

    // MARK: - Edit chrome

    private func circle(_ button: UIButton, symbol: String, color: UIColor, size: CGFloat) {
        let config = UIImage.SymbolConfiguration(pointSize: size * 0.42, weight: .heavy)
        button.setImage(UIImage(systemName: symbol, withConfiguration: config), for: .normal)
        button.tintColor = .white
        button.backgroundColor = color
        button.layer.cornerRadius = size / 2
        button.layer.shadowColor = UIColor.black.cgColor
        button.layer.shadowOpacity = 0.35
        button.layer.shadowRadius = 6
        button.layer.shadowOffset = CGSize(width: 0, height: 3)
        button.isHidden = true
    }

    private func buildEditChrome() {
        circle(addButton, symbol: "plus", color: UIColor(red: 0.2, green: 0.72, blue: 0.33, alpha: 1), size: 56)
        addButton.accessibilityLabel = "Add a button"
        addButton.showsMenuAsPrimaryAction = true
        circle(resetButton, symbol: "arrow.counterclockwise", color: UIColor(red: 0.95, green: 0.55, blue: 0.2, alpha: 1), size: 56)
        resetButton.accessibilityLabel = "Reset layout"
        resetButton.addTarget(self, action: #selector(resetTapped), for: .touchUpInside)
        circle(undoButton, symbol: "arrow.uturn.backward", color: UIColor(white: 0.24, alpha: 0.95), size: 56)
        undoButton.accessibilityLabel = "Undo"
        undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        circle(copyButton, symbol: "plus.square.on.square", color: UIColor(white: 0.24, alpha: 0.95), size: 56)
        copyButton.accessibilityLabel = "Duplicate the selected control"
        copyButton.addTarget(self, action: #selector(copyTapped), for: .touchUpInside)
        guides.strokeColor = PadStyle.editYellow.withAlphaComponent(0.8).cgColor
        guides.lineWidth = 1
        guides.lineDashPattern = [4, 4]
        layer.addSublayer(guides)
        circle(deleteBadge, symbol: "xmark", color: UIColor(red: 0.9, green: 0.22, blue: 0.24, alpha: 1), size: 30)
        deleteBadge.layer.borderColor = UIColor.white.cgColor
        deleteBadge.layer.borderWidth = 2
        deleteBadge.accessibilityLabel = "Delete this button"
        deleteBadge.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        circle(resizeGrip, symbol: "arrow.up.left.and.arrow.down.right", color: UIColor(white: 0.15, alpha: 0.9), size: 30)
        resizeGrip.layer.borderColor = UIColor.white.cgColor
        resizeGrip.layer.borderWidth = 2
        resizeGrip.accessibilityLabel = "Drag to resize"
        resizeGrip.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(resizeDrag(_:))))

        hint.font = NexFont.ui(12)
        hint.textColor = UIColor(white: 1, alpha: 0.85)
        hint.textAlignment = .center
        hint.numberOfLines = 2
        hint.isHidden = true
        hint.isUserInteractionEnabled = false
        hint.text = "Drag to move · tap to select · tap again to edit"

        [hint, addButton, resetButton, undoButton, copyButton, deleteBadge, resizeGrip].forEach { addSubview($0) }
        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    private func bringEditChromeToFront() {
        [hint, addButton, resetButton, undoButton, copyButton, deleteBadge, resizeGrip].forEach { bringSubviewToFront($0) }
    }

    private func layoutEditChrome() {
        let rect = area
        let size: CGFloat = 56
        let gap: CGFloat = 12
        // 11.0.0: on a wide screen the control bar covers the top, so these sit at the bottom, between the pads.
        let wide = rect.width > rect.height
        let top = wide ? rect.maxY - size - 12 : rect.minY + 10
        let row = [undoButton, addButton, copyButton, resetButton]
        let width = CGFloat(row.count) * size + CGFloat(row.count - 1) * gap
        for (index, button) in row.enumerated() {
            button.frame = CGRect(x: rect.midX - width / 2 + CGFloat(index) * (size + gap), y: top, width: size, height: size)
        }
        undoButton.isEnabled = !undoStack.isEmpty
        undoButton.alpha = undoStack.isEmpty ? 0.4 : 1
        copyButton.isEnabled = selectedID != nil
        copyButton.alpha = selectedID == nil ? 0.4 : 1
        guides.frame = bounds
        hint.frame = CGRect(x: rect.midX - 180, y: wide ? top - 38 : top + size + 6, width: 360, height: 32)

        if isEditing, let id = selectedID, let control = views[id] {
            let frame = control.frame
            deleteBadge.isHidden = false
            resizeGrip.isHidden = false
            deleteBadge.frame = CGRect(x: frame.minX - 10, y: frame.minY - 10, width: 30, height: 30)
            resizeGrip.frame = CGRect(x: frame.maxX - 20, y: frame.minY - 10, width: 30, height: 30)
        } else {
            deleteBadge.isHidden = true
            resizeGrip.isHidden = true
        }
    }

    // MARK: - Edit mode

    func beginEditing() {
        guard !isEditing else { return }
        isEditing = true
        isHidden = false
        startProfile = profile
        selectedID = nil
        backgroundColor = UIColor(white: 0, alpha: 0.28)
        addButton.isHidden = false
        resetButton.isHidden = false
        undoButton.isHidden = false
        copyButton.isHidden = false
        undoStack = []
        hint.isHidden = false
        addButton.menu = addMenu()
        rebuild()
        setNeedsLayout()
        onEditingChanged?(true)
    }

    func endEditing(save: Bool) {
        guard isEditing else { return }
        isEditing = false
        selectedID = nil
        backgroundColor = .clear
        addButton.isHidden = true
        resetButton.isHidden = true
        undoButton.isHidden = true
        copyButton.isHidden = true
        guides.path = nil
        undoStack = []
        deleteBadge.isHidden = true
        resizeGrip.isHidden = true
        hint.isHidden = true
        if !save, let start = startProfile { profile = start }
        startProfile = nil
        rebuild()
        setNeedsLayout()
        if save { onSave?(profile) }
        onEditingChanged?(false)
    }

    private func addEditGestures(to control: ControlView) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragControl(_:)))
        control.addGestureRecognizer(pan)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapControl(_:)))
        control.addGestureRecognizer(tap)
    }

    private func change(_ id: UUID, _ edit: (inout ControlItem) -> Void) {
        var items = currentItems
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        edit(&items[index])
        profile.setItems(items, landscape: isLandscape)
        views[id]?.apply(items[index])
        setNeedsLayout()
    }

    /// Call before a change; a drag or a resize counts as one step.
    private func remember() {
        undoStack.append(profile)
        if undoStack.count > 40 { undoStack.removeFirst() }
    }

    @objc private func undoTapped() {
        guard let last = undoStack.popLast() else { return }
        profile = last
        selectedID = nil
        rebuild()
        setNeedsLayout()
        addButton.menu = addMenu()
        selection.selectionChanged()
    }

    @objc private func copyTapped() {
        guard let id = selectedID, var item = currentItems.first(where: { $0.id == id }),
              currentItems.count < LayoutProfile.maxControls else { return }
        remember()
        item.id = UUID()
        item.x = item.x > 0.85 ? item.x - 0.08 : item.x + 0.08
        var items = currentItems
        items.append(item)
        profile.setItems(items, landscape: isLandscape)
        selectedID = item.id
        rebuild()
        setNeedsLayout()
        addButton.menu = addMenu()
        haptic?.impactOccurred()
    }

    /// While dragging: the control snaps to the middle of the screen and to the rows and columns of the others, and a line
    /// shows what it lines up with.
    private func snapped(_ point: CGPoint, id: UUID, in rect: CGRect) -> CGPoint {
        let reach: CGFloat = 7
        var result = point
        let path = UIBezierPath()
        let others = views.filter { $0.key != id && !$0.value.isHidden }.map { CGPoint(x: $0.value.frame.midX, y: $0.value.frame.midY) }
        let columns = others.map(\.x) + [rect.midX], rows = others.map(\.y) + [rect.midY]
        if let x = columns.min(by: { abs($0 - point.x) < abs($1 - point.x) }), abs(x - point.x) < reach {
            result.x = x
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        if let y = rows.min(by: { abs($0 - point.y) < abs($1 - point.y) }), abs(y - point.y) < reach {
            result.y = y
            path.move(to: CGPoint(x: rect.minX, y: y))
            path.addLine(to: CGPoint(x: rect.maxX, y: y))
        }
        guides.path = path.isEmpty ? nil : path.cgPath
        return result
    }

    private func select(_ id: UUID?) {
        if id != selectedID { selection.selectionChanged() }
        selectedID = id
        for (key, control) in views { control.isSelected = key == id }
        setNeedsLayout()
    }

    @objc private func backgroundTapped(_ gesture: UITapGestureRecognizer) {
        guard isEditing else { return }
        let point = gesture.location(in: self)
        if views.values.contains(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }) { return }
        if deleteBadge.frame.contains(point) || resizeGrip.frame.contains(point) { return }
        select(nil)
    }

    @objc private func tapControl(_ gesture: UITapGestureRecognizer) {
        guard let control = gesture.view as? ControlView else { return }
        let id = control.item.id
        if selectedID == id {
            openEditor(id)
        } else {
            select(id)
        }
    }

    private func openEditor(_ id: UUID) {
        guard let item = currentItems.first(where: { $0.id == id }) else { return }
        onEditItem?(item) { [weak self] result in
            guard let self else { return }
            self.remember()
            if let result {
                self.change(id) { $0 = result }
                self.views[id]?.removeFromSuperview()
                self.rebuild()
            } else {
                self.remove(id, keepUndo: false)
            }
            self.setNeedsLayout()
        }
    }

    @objc private func dragControl(_ gesture: UIPanGestureRecognizer) {
        guard let control = gesture.view as? ControlView else { return }
        let id = control.item.id
        if gesture.state == .began {
            remember()
            select(id)
        }
        let rect = area
        guard rect.width > 0, rect.height > 0 else { return }
        let point = snapped(gesture.location(in: self), id: id, in: rect)
        if gesture.state == .ended || gesture.state == .cancelled { guides.path = nil }
        let spot = PadPlacement.position(of: point, in: rect)
        var x = spot.x
        var y = spot.y
        x = min(max(x, 0), 1)
        y = min(max(y, 0), 1)
        change(id) { $0.x = x; $0.y = y }
    }

    @objc private func resizeDrag(_ gesture: UIPanGestureRecognizer) {
        guard let id = selectedID, let control = views[id] else { return }
        if gesture.state == .began {
            remember()
            resizeStart = control.item.size
        }
        let point = gesture.location(in: self)
        let center = CGPoint(x: control.frame.midX, y: control.frame.midY)
        let distance = Double(max(abs(point.x - center.x), abs(point.y - center.y)))
        let size = min(max(distance * 2, 36), 260)
        change(id) { $0.size = size.rounded() }
    }

    @objc private func deleteTapped() {
        guard let id = selectedID else { return }
        remove(id)
    }

    private func remove(_ id: UUID, keepUndo: Bool = true) {
        if keepUndo { remember() }
        var items = currentItems
        items.removeAll { $0.id == id }
        profile.setItems(items, landscape: isLandscape)
        selectedID = nil
        rebuild()
        setNeedsLayout()
        addButton.menu = addMenu()
    }

    @objc private func resetTapped() {
        let reset = { [weak self] in
            guard let self else { return }
            self.remember()
            guard let fresh = self.onReset?() else { return }
            self.profile = fresh
            self.selectedID = nil
            self.rebuild()
            self.setNeedsLayout()
        }
        if let confirm = onConfirmReset { confirm(reset) } else { reset() }
    }

    private func addMenu() -> UIMenu {
        let full = currentItems.count >= LayoutProfile.maxControls
        func entry(_ title: String, _ symbol: String, _ action: ControlAction, _ keyCode: Int? = nil, _ label: String? = nil) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol), attributes: full ? .disabled : []) { [weak self] _ in
                self?.add(action, keyCode: keyCode, label: label)
            }
        }
        let main: [UIMenuElement] = [
            entry("Button", "circle.fill", .key, 13),
            entry("Joystick", "circle.circle", .joystick),
            entry("D-Pad", "dpad", .dpad),
        ]
        let actions: [UIMenuElement] = [
            entry("OK", "checkmark.circle", .confirm),
            entry("Cancel", "xmark.circle", .cancel),
            entry("Menu", "line.3.horizontal", .menu),
            entry("Dash", "hare", .dash),
            entry("Fast Forward", "forward", .fastForward),
            entry("Scroll Up", "arrow.up.to.line", .scrollUp),
            entry("Scroll Down", "arrow.down.to.line", .scrollDown),
        ]
        let mouse: [UIMenuElement] = [
            entry("Left Click", "cursorarrow.click", .mouseLeft),
            entry("Right Click", "cursorarrow.click.2", .mouseRight),
        ]
        let app: [UIMenuElement] = [
            entry("Quick Save", "bolt.circle", .quickSave),
            entry("Quick Load", "bolt.horizontal.circle", .quickLoad),
            entry("Game Panel", "square.grid.2x2", .gamePanel),
            entry("Show Keyboard", "keyboard", .showKeyboard),
        ]
        let presets: [UIMenuElement] = LayoutPreset.allCases.map { preset in
            UIAction(title: preset.title, image: UIImage(systemName: preset.symbol)) { [weak self] _ in
                self?.usePreset(preset)
            }
        }
        return UIMenu(title: full ? "Up to \(LayoutProfile.maxControls) controls" : "Add",
                      children: [UIMenu(options: .displayInline, children: main),
                                 UIMenu(title: "Game Action", image: UIImage(systemName: "gamecontroller"), children: actions),
                                 UIMenu(title: "Mouse", image: UIImage(systemName: "computermouse"), children: mouse),
                                 UIMenu(title: "NexPlay", image: UIImage(systemName: "square.grid.2x2"), children: app),
                                 UIMenu(title: "Presets", image: UIImage(systemName: "square.on.square"), children: presets),
                                 UIMenu(options: .displayInline, children: [
                                     UIAction(title: "Extras…", subtitle: "Key bar, radial menu, turbo, gyro, gestures",
                                              image: UIImage(systemName: "sparkles")) { [weak self] _ in self?.onExtras?() },
                                 ])])
    }

    /// Edit mode: replaces both orientations with a preset (Done saves it, the reset arrow undoes it).
    private func usePreset(_ preset: LayoutPreset) {
        guard let fresh = onPreset?(preset) else { return }
        remember()
        profile = fresh
        selectedID = nil
        rebuild()
        setNeedsLayout()
        addButton.menu = addMenu()
        haptic?.impactOccurred()
    }

    /// Outside edit mode (Game Panel): shows a preset and saves it as the game's layout.
    func applyPreset(_ preset: LayoutPreset) {
        guard !isEditing, let fresh = onPreset?(preset) else { return }
        profile = fresh
        shownLandscape = nil
        setNeedsLayout()
        onSave?(fresh)
    }

    private func add(_ action: ControlAction, keyCode: Int?, label: String?) {
        guard currentItems.count < LayoutProfile.maxControls else { return }
        remember()
        let size: Double = action.isDirectional ? 150 : 62
        var item = ControlItem(action: action, keyCode: keyCode, x: 0.5, y: 0.5, size: size, label: label)
        if action == .key { item.color = ControlColor.red.rawValue }
        var items = currentItems
        items.append(item)
        profile.setItems(items, landscape: isLandscape)
        selectedID = item.id
        rebuild()
        setNeedsLayout()
        addButton.menu = addMenu()
        haptic?.impactOccurred()
    }
}

/// 9.0.0: where a control's saved position (0...1 of the safe area) lands on screen. On a screen bigger than a
/// phone (iPad) controls near an edge keep their distance from that edge as on a phone, so the D-pad and buttons
/// stay under the thumbs; controls towards the middle move proportionally (the middle stays the middle).
/// Positions are saved in the same 0...1 numbers, so one layout works on iPhone and iPad.
enum PadPlacement {
    /// The phone-sized area positions are kept to near the edges (landscape; swapped for portrait).
    private static func reference(for rect: CGRect) -> CGSize {
        rect.width >= rect.height ? CGSize(width: 880, height: 420) : CGSize(width: 420, height: 880)
    }

    static func point(x: Double, y: Double, in rect: CGRect) -> CGPoint {
        let ref = reference(for: rect)
        return CGPoint(x: rect.minX + map(x, length: Double(rect.width), reference: Double(ref.width)),
                       y: rect.minY + map(y, length: Double(rect.height), reference: Double(ref.height)))
    }

    static func position(of point: CGPoint, in rect: CGRect) -> (x: Double, y: Double) {
        let ref = reference(for: rect)
        return (x: unmap(Double(point.x - rect.minX), length: Double(rect.width), reference: Double(ref.width)),
                y: unmap(Double(point.y - rect.minY), length: Double(rect.height), reference: Double(ref.height)))
    }

    /// Distance along one axis. Plain proportion when the screen is not bigger than the reference.
    private static func map(_ value: Double, length: Double, reference: Double) -> Double {
        guard length > reference + 1, reference > 0 else { return value * length }
        let v = min(max(value, 0), 1)
        let edge = min(v, 1 - v)
        let anchored = v <= 0.5 ? edge * reference : length - edge * reference
        let t = edge / 0.5
        let blend = t * t
        return anchored * (1 - blend) + v * length * blend
    }

    /// The inverse of `map` (it rises steadily, so halving the interval finds it).
    private static func unmap(_ distance: Double, length: Double, reference: Double) -> Double {
        guard length > 0 else { return 0 }
        guard length > reference + 1, reference > 0 else { return distance / length }
        var low = 0.0
        var high = 1.0
        for _ in 0..<40 {
            let mid = (low + high) / 2
            if map(mid, length: length, reference: reference) < distance { low = mid } else { high = mid }
        }
        return (low + high) / 2
    }
}
