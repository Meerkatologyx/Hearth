import SwiftUI

/// Android key codes the remote sends with `input keyevent`.
enum FireKey: Int {
    case up = 19, down = 20, left = 21, right = 22, center = 23
    case back = 4, home = 3, menu = 82
    case playPause = 85, rewind = 89, fastForward = 90, next = 87, previous = 88
    case volumeUp = 24, volumeDown = 25, mute = 164
    case power = 26, sleep = 223, wakeUp = 224
    case settings = 176, search = 84, enter = 66, delete = 67
}

struct TVApp: Identifiable, Hashable {
    var id: String { package }
    let package: String
    let name: String
    let colorHex: String
    let symbol: String?

    var color: Color { Color(hex: colorHex) }
    var initial: String { String(name.prefix(1)).uppercased() }
}

enum TVCatalog {
    private static let known: [String: (name: String, color: String, symbol: String?)] = [
        "com.netflix.ninja": ("Netflix", "#E50914", nil),
        "com.amazon.firetv.youtube": ("YouTube", "#FF0033", "play.rectangle.fill"),
        "com.google.android.youtube.tv": ("YouTube", "#FF0033", "play.rectangle.fill"),
        "com.amazon.firetv.youtube.tv": ("YouTube TV", "#FF0033", "play.tv.fill"),
        "com.google.android.youtube.tvunplugged": ("YouTube TV", "#FF0033", "play.tv.fill"),
        "com.amazon.avod": ("Prime Video", "#1A98FF", "play.fill"),
        "com.amazon.avod.thirdpartyclient": ("Prime Video", "#1A98FF", "play.fill"),
        "com.disney.disneyplus": ("Disney+", "#113CCF", "sparkles"),
        "com.hulu.plus": ("Hulu", "#1CE783", nil),
        "com.wbd.stream": ("Max", "#002BE7", nil),
        "com.hbo.hbonow": ("HBO Max", "#5822B4", nil),
        "com.spotify.tv.android": ("Spotify", "#1DB954", "music.note"),
        "com.plexapp.android": ("Plex", "#E5A00D", "play.circle.fill"),
        "tv.twitch.android.app": ("Twitch", "#9146FF", "bubble.left.fill"),
        "tv.twitch.android.viewer": ("Twitch", "#9146FF", "bubble.left.fill"),
        "com.apple.atve.amazon.appletv": ("Apple TV", "#3A3A3C", "appletv.fill"),
        "com.peacocktv.peacockandroid": ("Peacock", "#2C2C2C", nil),
        "com.cbs.ott": ("Paramount+", "#0064FF", "mountain.2.fill"),
        "org.xbmc.kodi": ("Kodi", "#17B2E7", nil),
        "com.stremio.one": ("Stremio", "#7B5BF5", nil),
        "tv.pluto.android": ("Pluto TV", "#FFF200", nil),
        "com.crunchyroll.crunchyroid": ("Crunchyroll", "#F47521", nil),
        "com.fubotv.android": ("Fubo", "#FA4616", nil),
        "com.sling": ("Sling TV", "#0F7CFF", nil),
        "com.amazon.cloud9": ("Silk Browser", "#2D9CDB", "globe"),
        "com.amazon.venezia": ("Appstore", "#FF9900", "bag.fill"),
        "com.amazon.tv.music": ("Amazon Music", "#25D1DA", "music.note"),
        "com.amazon.bueller.music": ("Amazon Music", "#25D1DA", "music.note"),
        "com.amazon.firebat": ("Prime Video", "#1A98FF", "play.fill"),
        "com.tubitv": ("Tubi", "#FA382F", nil),
        "com.vudu.android.app": ("Fandango", "#3567F6", nil),
        "com.amazon.imdb.tv.android.app": ("Freevee", "#FFC800", nil),
        "com.discovery.discoveryplus.firetv": ("discovery+", "#2175D9", nil),
        "com.espn.score_center": ("ESPN", "#D00000", "sportscourt.fill"),
        "com.nvidia.geforcenow": ("GeForce NOW", "#76B900", "gamecontroller.fill"),
        "com.valvesoftware.steamlink": ("Steam Link", "#1B2838", "gamecontroller.fill"),
        "com.xbox.xcloud": ("Xbox", "#107C10", "gamecontroller.fill"),
        "com.liskovsoft.smarttubetv.beta": ("SmartTube", "#E53935", "play.rectangle.fill"),
        "com.teamsmart.videomanager.tv": ("SmartTube", "#E53935", "play.rectangle.fill"),
        "com.liskovsoft.smarttubetv": ("SmartTube", "#E53935", "play.rectangle.fill"),
        "com.amazon.dee.app": ("Alexa", "#00CAFF", "waveform"),
    ]

    private static let fallbackColors = ["#5E5CE6", "#0A84FF", "#30B0C7", "#34C759", "#FF9F0A", "#FF375F", "#BF5AF2", "#64D2FF"]

    static func isKnown(_ package: String) -> Bool { known[package] != nil }

    static func app(for package: String) -> TVApp {
        if let k = known[package] {
            return TVApp(package: package, name: k.name, colorHex: k.color, symbol: k.symbol)
        }
        return TVApp(package: package, name: prettyName(package), colorHex: fallbackColor(package), symbol: nil)
    }

    static func name(for package: String) -> String {
        known[package]?.name ?? prettyName(package)
    }

    private static func fallbackColor(_ package: String) -> String {
        let sum = package.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return fallbackColors[sum % fallbackColors.count]
    }

    private static func prettyName(_ package: String) -> String {
        let skip: Set<String> = ["com", "org", "net", "tv", "android", "app", "apps", "firetv", "amazon", "mobile", "ott", "atv", "leanback", "androidtv", "player", "release"]
        let parts = package.split(separator: ".").map(String.init).filter { !skip.contains($0.lowercased()) }
        let pick = parts.max(by: { $0.count < $1.count }) ?? package
        return pick.prefix(1).uppercased() + pick.dropFirst()
    }
}
