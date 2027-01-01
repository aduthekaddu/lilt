import Foundation

/// What a unit measures, as powers of what it is made of: a speed is length 1, time -1.
struct LineDimension: Hashable, Sendable {
    var length = 0, mass = 0, time = 0, temperature = 0, data = 0, angle = 0, screen = 0, money = 0

    static let length = LineDimension(length: 1), area = LineDimension(length: 2), volume = LineDimension(length: 3)
    static let mass = LineDimension(mass: 1), time = LineDimension(time: 1), temperature = LineDimension(temperature: 1)
    static let data = LineDimension(data: 1), dataRate = LineDimension(time: -1, data: 1)
    static let speed = LineDimension(length: 1, time: -1), angle = LineDimension(angle: 1), screen = LineDimension(screen: 1)
    static let energy = LineDimension(length: 2, mass: 1, time: -2), power = LineDimension(length: 2, mass: 1, time: -3)
    static let pressure = LineDimension(length: -1, mass: 1, time: -2), money = LineDimension(money: 1)

    var isNothing: Bool { self == LineDimension() }

    func joined(_ other: LineDimension, sign: Int = 1) -> LineDimension {
        LineDimension(length: length + sign * other.length, mass: mass + sign * other.mass, time: time + sign * other.time,
                      temperature: temperature + sign * other.temperature, data: data + sign * other.data,
                      angle: angle + sign * other.angle, screen: screen + sign * other.screen, money: money + sign * other.money)
    }
}

struct LineUnit: Equatable, Sendable {
    /// What is written after a number, or before it for money.
    var symbol: String
    var measures: LineDimension
    /// How many of the base unit one of these is. Metres, kilograms, seconds, bytes, degrees and pixels are base units.
    var factor: Decimal
    /// Only degrees Celsius and Fahrenheit do not start at zero.
    var offset: Decimal = 0

    func base(_ number: Decimal) -> Decimal { number * factor + offset }
    func from(base: Decimal) -> Decimal { (base - offset) / factor }

    /// The currency in it, also in what something costs an hour.
    var currency: Character? { measures.money == 0 ? nil : symbol.first(where: \.isCurrencySymbol) }

    /// `number` of this, written out.
    func write(_ number: String) -> String {
        if measures == .money { return number.hasPrefix("−") ? "−\(symbol)\(number.dropFirst())" : symbol + number }
        if symbol.hasPrefix("°") { return number + symbol }
        // The units that are written out: 1 day, 2 days.
        return "\(number) \(number == "1" && ["days", "weeks", "months", "years"].contains(symbol) ? String(symbol.dropLast()) : symbol)"
    }
}

/// Every unit the line knows, by every name people type.
enum LineUnits {
    /// The units with this name, the likeliest first: "m" is a metre, and a minute where time is meant.
    /// Capitals count where they change the meaning (Mb and MB), and nowhere else.
    static func named(_ name: String) -> [LineUnit] {
        if let units = byName[name] ?? byName[name.lowercased()] { return units }
        // "miles per hour" and "meters/sec"
        let parts = name.replacing(" per ", with: "/").split(separator: "/").map(String.init)
        guard parts.count == 2, let above = (byName[parts[0]] ?? byName[parts[0].lowercased()])?.first,
              let below = byName[parts[1].lowercased()]?.last(where: { $0.measures == .time }) else { return [] }
        let short = "\(above.symbol)/\(below.symbol)"
        return byName[short] ?? byName[short.lowercased()] ?? []
    }

    static let longestName = 3

    /// The unit whose name starts with this, for a word still being typed.
    static func starting(with start: String, measuring: LineDimension) -> LineUnit? {
        guard start.count > 1 else { return nil }
        let names = byName.filter { name, units in name.hasPrefix(start.lowercased()) && units.contains { $0.measures == measuring } }
        guard let name = names.keys.min(by: { ($0.count, $0) < ($1.count, $1) }) else { return nil }
        return names[name]?.first { $0.measures == measuring }
    }

    /// The unit that is exactly this much of a base unit, or the usual one for what it measures.
    static func measuring(_ measures: LineDimension, factor: Decimal, like: LineUnit) -> LineUnit? {
        let units = all.map(\.unit).filter { $0.measures == measures && $0.offset == 0 }
        if let same = units.first(where: { abs($0.factor / factor - 1) < LineNumbers.tenTo(-20) }) { return same }
        let isImperial = ["mi", "ft", "yd", "in"].contains(like.symbol)
        let usual: String? = switch measures {
        case .length: isImperial ? "mi" : "km"
        case .area: isImperial ? "ft²" : "m²"
        case .volume: "l"
        case .speed: isImperial ? "mph" : "km/h"
        case .time: "s"
        case .data: "MB"
        case .dataRate: "MB/s"
        case .energy: "kWh"
        case .power: "W"
        default: nil
        }
        return units.first { $0.symbol == usual }
    }

    /// What a length on its own is turned into, and so on. The other way round comes from the table.
    static func partner(of unit: LineUnit) -> LineUnit? {
        partners[unit.symbol].flatMap { named($0).first { $0.measures == unit.measures } }
    }

    private static let partners: [String: String] = [
        "km": "mi", "mi": "km", "m": "ft", "ft": "m", "cm": "in", "in": "cm", "mm": "in", "yd": "m", "nmi": "km",
        "kg": "lb", "lb": "kg", "g": "oz", "oz": "g", "st": "kg", "t": "lb",
        "°C": "°F", "°F": "°C", "K": "°C",
        "l": "gal", "gal": "l", "ml": "fl oz", "fl oz": "ml", "cup": "ml", "tbsp": "ml", "tsp": "ml", "pint": "ml", "qt": "l", "m³": "l",
        "m²": "ft²", "ft²": "m²", "acre": "ha", "ha": "acre", "km²": "mi²", "mi²": "km²",
        "km/h": "mph", "mph": "km/h", "m/s": "km/h", "kn": "km/h",
        "kcal": "kJ", "kJ": "kcal", "kWh": "MJ", "hp": "kW", "kW": "hp", "psi": "bar", "bar": "psi", "atm": "bar",
        "rem": "px", "em": "px", "px": "rem", "pt": "px", "rad": "°", "°": "rad",
        "GB": "GiB", "GiB": "GB", "MB": "KB", "TB": "GB", "Mbps": "MB/s", "MB/s": "Mbps", "Gbps": "MB/s",
    ]

    private struct Entry: Sendable {
        var unit: LineUnit
        var names: [String]
    }

    private static let byName: [String: [LineUnit]] = {
        var result: [String: [LineUnit]] = [:]
        for entry in all {
            for name in entry.names { result[name, default: []].append(entry.unit) }
        }
        return result
    }()

    private static func entry(_ symbol: String, _ measures: LineDimension, _ factor: String, offset: String = "0", _ names: String) -> Entry {
        let number = { (text: String) in Decimal(string: text, locale: Locale(identifier: "en_US_POSIX"))! }
        let parts = factor.split(separator: "/").map(String.init)
        let factor = parts.count == 2 ? number(parts[0]) / number(parts[1]) : number(factor)
        return Entry(unit: LineUnit(symbol: symbol, measures: measures, factor: factor, offset: number(offset)),
                     names: names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }

    /// Where a name stands more than once, the first unit with it is the likelier one.
    private static let all: [Entry] = [
        entry("m", .length, "1", "m,meter,meters,metre,metres"),
        entry("km", .length, "1000", "km,kms,kilometer,kilometers,kilometre,kilometres"),
        entry("cm", .length, "0.01", "cm,cms,centimeter,centimeters,centimetre,centimetres"),
        entry("mm", .length, "0.001", "mm,millimeter,millimeters,millimetre,millimetres"),
        entry("µm", .length, "0.000001", "µm,μm,um,micron,microns,micrometer,micrometers,micrometre,micrometres"),
        entry("nm", .length, "0.000000001", "nm,nanometer,nanometers,nanometre,nanometres"),
        entry("in", .length, "0.0254", "in,inch,inches"),
        entry("ft", .length, "0.3048", "ft,foot,feet"),
        entry("yd", .length, "0.9144", "yd,yds,yard,yards"),
        entry("mi", .length, "1609.344", "mi,mile,miles"),
        entry("nmi", .length, "1852", "nmi,nautical mile,nautical miles"),
        entry("au", .length, "149597870700", "au,astronomical unit,astronomical units"),
        entry("ly", .length, "9460730472580800", "ly,light year,light years,lightyear,lightyears"),

        entry("kg", .mass, "1", "kg,kgs,kilo,kilos,kilogram,kilograms"),
        entry("g", .mass, "0.001", "g,gm,gram,grams"),
        entry("mg", .mass, "0.000001", "mg,milligram,milligrams"),
        entry("t", .mass, "1000", "t,ton,tons,tonne,tonnes,metric ton,metric tons"),
        entry("lb", .mass, "0.45359237", "lb,lbs,pound,pounds"),
        entry("oz", .mass, "0.028349523125", "oz,ounce,ounces"),
        entry("st", .mass, "6.35029318", "st,stone,stones"),

        entry("°C", .temperature, "1", offset: "273.15", "°c,c,celsius,centigrade,degree celsius,degrees celsius,degrees c,degree c,deg c"),
        entry("°F", .temperature, "5/9", offset: "255.37222222222222222222222222222222222",
              "°f,f,fahrenheit,degree fahrenheit,degrees fahrenheit,degrees f,degree f,deg f"),
        entry("K", .temperature, "1", "K,kelvin"),

        entry("s", .time, "1", "s,sec,secs,second,seconds"),
        entry("min", .time, "60", "min,mins,minute,minutes,m"),
        entry("h", .time, "3600", "h,hr,hrs,hour,hours"),
        entry("days", .time, "86400", "d,day,days"),
        entry("weeks", .time, "604800", "wk,wks,week,weeks,w"),
        entry("months", .time, "2629746", "mo,month,months"),
        entry("years", .time, "31556952", "yr,yrs,year,years"),
        entry("ms", .time, "0.001", "ms,millisecond,milliseconds"),
        entry("µs", .time, "0.000001", "µs,μs,us,microsecond,microseconds"),
        entry("ns", .time, "0.000000001", "ns,nanosecond,nanoseconds"),

        entry("B", .data, "1", "B,byte,bytes"),
        entry("KB", .data, "1000", "kb,kilobyte,kilobytes"),
        entry("MB", .data, "1000000", "mb,megabyte,megabytes"),
        entry("GB", .data, "1000000000", "gb,gigabyte,gigabytes,gigs,gig"),
        entry("TB", .data, "1000000000000", "tb,terabyte,terabytes"),
        entry("PB", .data, "1000000000000000", "pb,petabyte,petabytes"),
        entry("KiB", .data, "1024", "kib,kibibyte,kibibytes"),
        entry("MiB", .data, "1048576", "mib,mebibyte,mebibytes"),
        entry("GiB", .data, "1073741824", "gib,gibibyte,gibibytes"),
        entry("TiB", .data, "1099511627776", "tib,tebibyte,tebibytes"),
        entry("bit", .data, "0.125", "bit,bits"),
        entry("Kb", .data, "125", "Kb,kbit,kilobit,kilobits"),
        entry("Mb", .data, "125000", "Mb,mbit,megabit,megabits"),
        entry("Gb", .data, "125000000", "Gb,gbit,gigabit,gigabits"),
        entry("Tb", .data, "125000000000", "Tb,tbit,terabit,terabits"),

        entry("Mbps", .dataRate, "125000", "mbps,mbit/s,Mb/s,megabit/s,megabits/s"),
        entry("Kbps", .dataRate, "125", "kbps,kbit/s,Kb/s,kilobit/s,kilobits/s"),
        entry("Gbps", .dataRate, "125000000", "gbps,gbit/s,Gb/s,gigabit/s,gigabits/s"),
        entry("MB/s", .dataRate, "1000000", "MBps,mb/s"),
        entry("KB/s", .dataRate, "1000", "KBps,kb/s"),
        entry("GB/s", .dataRate, "1000000000", "GBps,gb/s"),

        entry("m²", .area, "1", "m²,m2,sqm,sq m,square meter,square meters,square metre,square metres"),
        entry("km²", .area, "1000000", "km²,km2,sq km,square kilometer,square kilometers,square kilometre,square kilometres"),
        entry("cm²", .area, "0.0001", "cm²,cm2,sq cm,square centimeter,square centimeters,square centimetre,square centimetres"),
        entry("mm²", .area, "0.000001", "mm²,mm2,sq mm"),
        entry("ft²", .area, "0.09290304", "ft²,ft2,sqft,sq ft,square foot,square feet"),
        entry("in²", .area, "0.00064516", "in²,in2,sq in,square inch,square inches"),
        entry("yd²", .area, "0.83612736", "yd²,yd2,sq yd,square yard,square yards"),
        entry("mi²", .area, "2589988.110336", "mi²,mi2,sq mi,square mile,square miles"),
        entry("acre", .area, "4046.8564224", "acre,acres"),
        entry("ha", .area, "10000", "ha,hectare,hectares"),

        entry("l", .volume, "0.001", "l,liter,liters,litre,litres,ltr"),
        entry("ml", .volume, "0.000001", "ml,milliliter,milliliters,millilitre,millilitres,cc"),
        entry("cl", .volume, "0.00001", "cl,centiliter,centiliters,centilitre,centilitres"),
        entry("dl", .volume, "0.0001", "dl,deciliter,deciliters,decilitre,decilitres"),
        entry("m³", .volume, "1", "m³,m3,cubic meter,cubic meters,cubic metre,cubic metres"),
        entry("cm³", .volume, "0.000001", "cm³,cm3,cubic centimeter,cubic centimeters,cubic centimetre,cubic centimetres"),
        entry("gal", .volume, "0.003785411784", "gal,gals,gallon,gallons,us gallon,us gallons"),
        entry("qt", .volume, "0.000946352946", "qt,quart,quarts"),
        entry("pint", .volume, "0.000473176473", "pint,pints,us pint,us pints"),
        entry("cup", .volume, "0.0002365882365", "cup,cups"),
        entry("fl oz", .volume, "0.0000295735295625", "fl oz,floz,fluid ounce,fluid ounces"),
        entry("tbsp", .volume, "0.00001478676478125", "tbsp,tablespoon,tablespoons"),
        entry("tsp", .volume, "0.00000492892159375", "tsp,teaspoon,teaspoons"),
        entry("UK gal", .volume, "0.00454609", "uk gal,uk gallon,uk gallons,imperial gallon,imperial gallons"),
        entry("UK pint", .volume, "0.00056826125", "uk pint,uk pints,imperial pint,imperial pints"),

        entry("km/h", .speed, "1000/3600", "km/h,kmh,kph,kmph,km/hr,kmp/h"),
        entry("mph", .speed, "1609.344/3600", "mph,mi/h,mi/hr"),
        entry("m/s", .speed, "1", "m/s,mps"),
        entry("ft/s", .speed, "0.3048", "ft/s"),
        entry("kn", .speed, "1852/3600", "kn,kt,kts,knot,knots"),

        entry("J", .energy, "1", "J,joule,joules"),
        entry("kJ", .energy, "1000", "kj,kilojoule,kilojoules"),
        entry("MJ", .energy, "1000000", "mj,megajoule,megajoules"),
        entry("cal", .energy, "4.184", "cal"),
        entry("kcal", .energy, "4184", "kcal,kcals,calorie,calories,kilocalorie,kilocalories"),
        entry("Wh", .energy, "3600", "wh,watt hour,watt hours"),
        entry("kWh", .energy, "3600000", "kwh,kilowatt hour,kilowatt hours"),
        entry("BTU", .energy, "1055.05585262", "btu,btus"),

        entry("W", .power, "1", "W,watt,watts"),
        entry("kW", .power, "1000", "kw,kilowatt,kilowatts"),
        entry("MW", .power, "1000000", "MW,megawatt,megawatts"),
        entry("hp", .power, "745.69987158227022", "hp,horsepower"),

        entry("Pa", .pressure, "1", "pa,pascal,pascals"),
        entry("kPa", .pressure, "1000", "kpa"),
        entry("hPa", .pressure, "100", "hpa,mbar,millibar,millibars"),
        entry("bar", .pressure, "100000", "bar,bars"),
        entry("psi", .pressure, "6894.757293168361", "psi"),
        entry("atm", .pressure, "101325", "atm,atmosphere,atmospheres"),
        entry("mmHg", .pressure, "133.322387415", "mmhg"),

        entry("°", .angle, "1", "°,deg,degs,degree,degrees"),
        entry("rad", .angle, "57.295779513082320876798154814105170332", "rad,rads,radian,radians"),
        entry("turn", .angle, "360", "turn,turns"),

        entry("px", .screen, "1", "px,pixel,pixels"),
        entry("rem", .screen, "16", "rem,rems"),
        entry("em", .screen, "16", "em,ems"),
        entry("pt", .screen, "4/3", "pt,pts"),

        entry("$", .money, "1", "$,usd,dollar,dollars"),
        entry("€", .money, "1", "€,eur,euro,euros"),
        entry("£", .money, "1", "£,gbp"),
        entry("₹", .money, "1", "₹,inr,rs,rupee,rupees"),
        entry("¥", .money, "1", "¥,jpy,yen"),
    ]
}
