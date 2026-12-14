import Foundation
import MediaPlayer

/**
 Registers the MPRemoteCommandCenter commands (Siri, Control Center) for the RCTVideo views
 with `enableRemoteCommands`, following the Android TV MediaSession (`PlayerMediaSession.kt`):
 same commands, executed natively, and the same lock (`RCTVideo.isTransportLocked`: ad or live).

 It never writes `nowPlayingInfo` and only removes its own targets.
 MPRemoteCommandCenter is shared by the whole app, so commands go to one view only:
 the last one that enabled them.
 */
final class RemoteCommandManager {
    static let shared = RemoteCommandManager()

    /// Same increment as the Android TV session (`ANDROID_TV_SEEK_INCREMENT_MS`).
    static let seekIncrementSeconds: Double = 30

    private let commandCenter = MPRemoteCommandCenter.shared()
    private var views: [WeakVideo] = []
    private var targets: [(command: MPRemoteCommand, target: Any)] = []

    private var owner: RCTVideo? {
        return views.last(where: { $0.view != nil })?.view
    }

    func register(view: RCTVideo) {
        onMain {
            self.views.removeAll { $0.view == nil || $0.view === view }
            self.views.append(WeakVideo(view: view))
            self.update()
        }
    }

    func unregister(view: RCTVideo) {
        onMain {
            self.views.removeAll { $0.view == nil || $0.view === view }
            self.update()
        }
    }

    /// Called when the lock of a view may have changed (ad start/end, item ready).
    func lockChanged(view: RCTVideo) {
        onMain {
            if self.owner === view {
                self.updateEnabled()
            }
        }
    }

    // MARK: - Private

    private func update() {
        // TEMP-REMOTE-COMMAND-LOG
        NSLog("[RemoteCommand] update: views=%d, owner=%@, targets=%d", views.count, owner == nil ? "none" : "present", targets.count)
        if owner == nil {
            removeTargets()
            return
        }

        if targets.isEmpty {
            addTargets()
        }
        updateEnabled()
    }

    private func addTargets() {
        addTarget(commandCenter.playCommand) { view, _ in
            view.remoteCommandSetPaused(false)
        }
        addTarget(commandCenter.pauseCommand) { view, _ in
            view.remoteCommandSetPaused(true)
        }
        addTarget(commandCenter.togglePlayPauseCommand) { view, _ in
            view.remoteCommandTogglePlayPause()
        }
        // "Stop" pauses, as on Android: it must not tear the player down behind the JS layer's back
        addTarget(commandCenter.stopCommand) { view, _ in
            view.remoteCommandSetPaused(true)
        }
        addTarget(commandCenter.changePlaybackPositionCommand) { view, event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return false }
            return view.remoteCommandSeek(to: event.positionTime)
        }

        let increment = [NSNumber(value: Self.seekIncrementSeconds)]
        commandCenter.skipForwardCommand.preferredIntervals = increment
        commandCenter.skipBackwardCommand.preferredIntervals = increment
        addTarget(commandCenter.skipForwardCommand) { view, event in
            view.remoteCommandSeek(by: Self.interval(of: event))
        }
        addTarget(commandCenter.skipBackwardCommand) { view, event in
            view.remoteCommandSeek(by: -Self.interval(of: event))
        }
        // next/previous track are not registered: the player only holds one item (same as Android)
    }

    private func addTarget(_ command: MPRemoteCommand, action: @escaping (RCTVideo, MPRemoteCommandEvent) -> Bool) {
        let target = command.addTarget { [weak self] event in
            // The lock is checked again here, as the Android SessionPlayer guards do
            guard let view = self?.owner, !view.isTransportLocked else {
                // TEMP-REMOTE-COMMAND-LOG
                NSLog("[RemoteCommand] %@ %@ -> commandFailed (owner: %@, locked)", self?.debugName(of: command) ?? "?", Self.debugDetails(of: event), self?.owner == nil ? "none" : "present")
                return .commandFailed
            }
            let handled = action(view, event)
            // TEMP-REMOTE-COMMAND-LOG
            NSLog("[RemoteCommand] %@ %@ -> %@", self?.debugName(of: command) ?? "?", Self.debugDetails(of: event), handled ? "success" : "commandFailed")
            return handled ? .success : .commandFailed
        }
        targets.append((command: command, target: target))
    }

    private func removeTargets() {
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = true
        }
        targets.removeAll()
    }

    /// Disabled commands are the equivalent of the commands removed by `SessionPlayer.getAvailableCommands()`.
    private func updateEnabled() {
        let isEnabled = !(owner?.isTransportLocked ?? true)
        // TEMP-REMOTE-COMMAND-LOG
        NSLog("[RemoteCommand] isEnabled=%@", isEnabled ? "true" : "false")
        for (command, _) in targets {
            command.isEnabled = isEnabled
        }
    }

    private static func interval(of event: MPRemoteCommandEvent) -> Double {
        let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 0
        return interval > 0 ? interval : seekIncrementSeconds
    }

    // TEMP-REMOTE-COMMAND-LOG
    private func debugName(of command: MPRemoteCommand) -> String {
        switch command {
        case commandCenter.playCommand: return "play"
        case commandCenter.pauseCommand: return "pause"
        case commandCenter.togglePlayPauseCommand: return "togglePlayPause"
        case commandCenter.stopCommand: return "stop"
        case commandCenter.changePlaybackPositionCommand: return "changePlaybackPosition"
        case commandCenter.skipForwardCommand: return "skipForward"
        case commandCenter.skipBackwardCommand: return "skipBackward"
        default: return String(describing: command)
        }
    }

    // TEMP-REMOTE-COMMAND-LOG
    private static func debugDetails(of event: MPRemoteCommandEvent) -> String {
        if let event = event as? MPChangePlaybackPositionCommandEvent {
            return "positionTime=\(event.positionTime)"
        }
        if let event = event as? MPSkipIntervalCommandEvent {
            return "interval=\(event.interval)"
        }
        return ""
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.async(execute: block)
        }
    }
}

private struct WeakVideo {
    weak var view: RCTVideo?
}
