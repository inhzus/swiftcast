extension UnitCategory {
    /// Plain multipliers: "1.2M * 3", "1B in M". No dimension, so they mix freely with
    /// plain numbers, and results show the full number unless a target is given.
    static let count = UnitCategory(id: "count", dimension: .none, units: [
        UnitDef("K", "thousand", 1000, aliases: ["thousand"], exact: ["K", "k"]),
        UnitDef("M", "million", 1000000, aliases: ["million", "mn"], exact: ["M"]),
        UnitDef("B", "billion", 1000000000, aliases: ["billion", "bn"], exact: ["B"]),
        UnitDef("T", "trillion", 1000000000000, aliases: ["trillion", "tn"], exact: ["T"]),
    ])
}
