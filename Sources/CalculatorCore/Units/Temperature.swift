extension UnitCategory {
    /// Base unit: kelvin. Affine, so only plain conversions ("30 C in F"), no arithmetic.
    /// "K" alone defaults to thousand unless °C or °F is in the query.
    static let temperature = UnitCategory(id: "temperature", dimension: Dimension(.temperature), units: [
        UnitDef("°C", "celsius", aliases: ["c", "°c", "celsius"]),
        UnitDef("°F", "fahrenheit", aliases: ["f", "°f", "fahrenheit"]),
        UnitDef("K", "kelvin", aliases: ["kelvin", "kelvins"], exact: ["K"]),
    ], allowsArithmetic: false)
}
