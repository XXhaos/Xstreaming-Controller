/// Public-to-the-owner facts only. Terminal outcomes have a separate channel
/// in the protocol and are never inferred from a stage or counter.
enum TaskProgress: Equatable {
    case findingGame, signingOutApex, recheckingApex, checkingExit
    case settings, reading, read(Int), saving
    case logout(done: Int, total: Int)
}
