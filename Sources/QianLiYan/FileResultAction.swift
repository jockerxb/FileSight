enum FileResultAction: Int, CaseIterable {
    case reveal, open

    static let preferenceKey = "filesight.file-result-action"

    var title: String {
        L10n.text(self == .reveal ? "在访达中显示" : "直接打开")
    }

    func resolving(alternate: Bool) -> Self {
        guard alternate else { return self }
        return self == .reveal ? .open : .reveal
    }
}
