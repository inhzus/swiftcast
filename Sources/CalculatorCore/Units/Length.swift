extension UnitCategory {
    /// Base unit: metres. "m" is case-sensitive, since "M" is a million.
    static let length = UnitCategory(id: "length", dimension: Dimension(.length), units: [
        UnitDef("nm", "nanometres", aliases: ["nm"]),
        UnitDef("µm", "micrometres", aliases: ["µm", "um"]),
        UnitDef("mm", "millimetres", aliases: ["mm"]),
        UnitDef("cm", "centimetres", aliases: ["cm"]),
        UnitDef("m", "metres", aliases: ["metre", "metres", "meter", "meters"], exact: ["m"]),
        UnitDef("km", "kilometres", aliases: ["km"]),
        UnitDef("in", "inches", aliases: ["in", "inch", "inches"]),
        UnitDef("ft", "feet", aliases: ["ft", "foot", "feet"]),
        UnitDef("yd", "yards", aliases: ["yd", "yard", "yards"]),
        UnitDef("mi", "miles", aliases: ["mi", "mile", "miles"]),
    ], ladder: ["mm", "cm", "m", "km"])

    /// Base unit: square metres. "m^2" also works, through dimension math.
    static let area = UnitCategory(id: "area", dimension: Dimension(.length, 2), units: [
        UnitDef("cm²", "square centimetres", aliases: ["cm²"]),
        UnitDef("m²", "square metres", aliases: ["m²", "sqm"]),
        UnitDef("km²", "square kilometres", aliases: ["km²"]),
        UnitDef("ha", "hectares", aliases: ["ha", "hectare", "hectares"]),
        UnitDef("acre", "acres", aliases: ["acre", "acres"]),
    ], ladder: ["cm²", "m²", "km²"])

    /// Base unit: cubic metres.
    static let volume = UnitCategory(id: "volume", dimension: Dimension(.length, 3), units: [
        UnitDef("mL", "millilitres", aliases: ["ml", "millilitre", "millilitres", "milliliter", "milliliters"]),
        UnitDef("L", "litres", aliases: ["l", "litre", "litres", "liter", "liters"]),
        UnitDef("m³", "cubic metres", aliases: ["m³"]),
        UnitDef("gal", "US gallons", aliases: ["gal", "gallon", "gallons"]),
    ], ladder: ["mL", "L"])
}
