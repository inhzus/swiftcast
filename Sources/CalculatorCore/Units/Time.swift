extension UnitCategory {
    /// Base unit: seconds. A year is 365.25 days.
    static let time = UnitCategory(id: "time", dimension: Dimension(.time), units: [
        UnitDef("ms", "milliseconds", aliases: ["ms", "millisecond", "milliseconds"]),
        UnitDef("s", "seconds", aliases: ["s", "sec", "secs", "second", "seconds"]),
        UnitDef("min", "minutes", aliases: ["min", "mins", "minute", "minutes"]),
        UnitDef("h", "hours", aliases: ["h", "hr", "hrs", "hour", "hours"]),
        UnitDef("d", "days", aliases: ["d", "day", "days"]),
        UnitDef("wk", "weeks", aliases: ["wk", "week", "weeks"]),
        UnitDef("yr", "years", aliases: ["yr", "year", "years"]),
    ], ladder: ["ms", "s", "min", "h", "d"])

    /// Base unit: metres per second. Compound speeds like "km/h" and "m/s" also work
    /// through dimension math; these are the names that don't split.
    static let speed = UnitCategory(id: "speed", dimension: Dimension(.length) / Dimension(.time), units: [
        UnitDef("km/h", "kilometres per hour", aliases: ["kph", "kmh"]),
        UnitDef("mph", "miles per hour", aliases: ["mph"]),
        UnitDef("kn", "knots", aliases: ["kn", "knot", "knots"]),
    ], ladder: ["km/h"])
}
