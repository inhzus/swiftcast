extension UnitCategory {
    /// Base unit: grams. "t" is case-sensitive, since "T" is a trillion.
    static let mass = UnitCategory(id: "mass", dimension: Dimension(.mass), units: [
        UnitDef("mg", "milligrams", aliases: ["mg", "milligram", "milligrams"]),
        UnitDef("g", "grams", aliases: ["g", "gram", "grams"]),
        UnitDef("kg", "kilograms", aliases: ["kg", "kilo", "kilos", "kilogram", "kilograms"]),
        UnitDef("t", "tonnes", aliases: ["tonne", "tonnes"], exact: ["t"]),
        UnitDef("oz", "ounces", aliases: ["oz", "ounce", "ounces"]),
        UnitDef("lb", "pounds", aliases: ["lb", "lbs", "pound", "pounds"]),
    ], ladder: ["mg", "g", "kg", "t"])
}
