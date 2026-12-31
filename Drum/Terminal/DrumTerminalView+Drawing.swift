import AppKit

extension DrumTerminalView {
    override func viewWillDraw() {
        super.viewWillDraw()
        if session?.mirror.isEnabled == false {
            timingObserver?.nativeDrawStarted(at: CACurrentMediaTime())
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        session?.mirror.markDirty()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        session?.mirror.setLiveResizing(true)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        session?.mirror.setLiveResizing(false)
    }
}
