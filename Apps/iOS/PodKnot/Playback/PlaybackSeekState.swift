/// Tracks the one current seek intent. An engine callback is meaningful only
/// when both its item identity (checked by the controller) and generation match.
struct PlaybackSeekState {
    enum Intent: Equatable {
        case user
        case remoteResume
        case listeningReset(resumeAfterSeek: Bool)
    }

    private(set) var generation: UInt64 = 0
    private(set) var pending: Intent?
    private(set) var suppressTime = false
    private(set) var awaitingExplicitSelection = false
    private(set) var preferLocalOnResume = false

    var isResetPending: Bool {
        if case .listeningReset = pending { return true }
        return false
    }

    var isRemoteResumePending: Bool { pending == .remoteResume }

    var isUserPending: Bool { pending == .user }

    mutating func beginExplicitSelection() {
        awaitingExplicitSelection = true
    }

    mutating func completeExplicitSelection() {
        awaitingExplicitSelection = false
    }

    mutating func invalidate() {
        generation &+= 1
        pending = nil
        awaitingExplicitSelection = false
        suppressTime = false
        preferLocalOnResume = false
    }

    mutating func beginUser(paused: Bool) -> UInt64 {
        generation &+= 1
        pending = .user
        preferLocalOnResume = paused
        return generation
    }

    mutating func beginRemoteResume() -> UInt64 {
        generation &+= 1
        pending = .remoteResume
        return generation
    }

    mutating func beginListeningReset(resumeAfterSeek: Bool) -> UInt64 {
        generation &+= 1
        pending = .listeningReset(resumeAfterSeek: resumeAfterSeek)
        preferLocalOnResume = false
        suppressTime = true
        return generation
    }

    mutating func consumeCompletion(generation completed: UInt64, succeeded: Bool) -> Intent? {
        guard completed == generation, let intent = pending else { return nil }
        pending = nil
        switch intent {
        case .user:
            if succeeded { suppressTime = false }
            else { preferLocalOnResume = false }
        case .listeningReset:
            suppressTime = false
        case .remoteResume:
            break
        }
        return intent
    }

    mutating func consumeLocalResumePreference() -> Bool {
        defer { preferLocalOnResume = false }
        return preferLocalOnResume
    }
}
