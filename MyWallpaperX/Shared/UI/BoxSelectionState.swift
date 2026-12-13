/// 每次框选都以手势开始时的选择为基准，收窄选框时不累加旧结果。
struct BoxSelectionState<ID: Hashable> {
    enum Mode { case select, deselect }

    let mode: Mode
    let initialIDs: Set<ID>

    func resolve(touching touchedIDs: Set<ID>) -> Set<ID> {
        var result = initialIDs
        switch mode {
        case .select:   result.formUnion(touchedIDs)
        case .deselect: result.subtract(touchedIDs)
        }
        return result
    }
}
