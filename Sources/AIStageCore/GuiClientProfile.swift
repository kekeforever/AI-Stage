import Foundation

public struct GuiNewChat: Codable, Equatable, Sendable {
    public var menu: [String]
    public var buttons: [String]
    public var titleContains: String

    public init(menu: [String] = [], buttons: [String] = [], titleContains: String = "") {
        self.menu = menu
        self.buttons = buttons
        self.titleContains = titleContains
    }
}

public struct GuiInputSpec: Codable, Equatable, Sendable {
    public var role: String
    public var descriptions: [String]
    public var valueSettable: Bool
    public var emptyUnreliable: Bool

    public var description: String { descriptions.first ?? "" }

    public init(role: String, descriptions: [String], valueSettable: Bool = true, emptyUnreliable: Bool = false) {
        self.role = role
        self.descriptions = descriptions
        self.valueSettable = valueSettable
        self.emptyUnreliable = emptyUnreliable
    }

    public init(role: String, description: String, valueSettable: Bool = true, emptyUnreliable: Bool = false) {
        self.init(
            role: role,
            descriptions: description.isEmpty ? [] : [description],
            valueSettable: valueSettable,
            emptyUnreliable: emptyUnreliable
        )
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        role = try container.decodeIfPresent(String.self, forKey: .role) ?? ""
        let listed = try container.decodeIfPresent([String].self, forKey: .descriptions) ?? []
        let single = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        if !listed.isEmpty {
            descriptions = listed
        } else if !single.isEmpty {
            descriptions = [single]
        } else {
            descriptions = []
        }
        valueSettable = try container.decodeIfPresent(Bool.self, forKey: .valueSettable) ?? true
        emptyUnreliable = try container.decodeIfPresent(Bool.self, forKey: .emptyUnreliable) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        try container.encode(descriptions, forKey: .descriptions)
        try container.encode(valueSettable, forKey: .valueSettable)
        try container.encode(emptyUnreliable, forKey: .emptyUnreliable)
    }

    private enum CodingKeys: String, CodingKey {
        case role, descriptions, description, valueSettable, emptyUnreliable
    }
}

public struct GuiSendSpec: Codable, Equatable, Sendable {
    public var labels: [String]
    public var fallback: String

    public init(labels: [String], fallback: String = "return") {
        self.labels = labels
        self.fallback = fallback
    }
}

public struct GuiModeSpec: Codable, Equatable, Sendable {
    public var popupDescription: String
    public var option: String
    public var skipWhenContains: String

    public init(popupDescription: String, option: String, skipWhenContains: String = "") {
        self.popupDescription = popupDescription
        self.option = option
        self.skipWhenContains = skipWhenContains
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        popupDescription = try container.decodeIfPresent(String.self, forKey: .popupDescription) ?? ""
        option = try container.decodeIfPresent(String.self, forKey: .option) ?? ""
        skipWhenContains = try container.decodeIfPresent(String.self, forKey: .skipWhenContains) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(popupDescription, forKey: .popupDescription)
        try container.encode(option, forKey: .option)
        try container.encode(skipWhenContains, forKey: .skipWhenContains)
    }

    private enum CodingKeys: String, CodingKey {
        case popupDescription, option, skipWhenContains
    }
}

public struct GuiCompletionSpec: Codable, Equatable, Sendable {
    public var kind: String
    public var path: String
    public var idleButtons: [String]
    public var labels: [String]
    public var heading: String

    public init(
        kind: String,
        path: String = "",
        idleButtons: [String] = [],
        labels: [String] = [],
        heading: String = ""
    ) {
        self.kind = kind
        self.path = path
        self.idleButtons = idleButtons
        self.labels = labels
        self.heading = heading
    }
}

public struct GuiClientProfile: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var displayName: String
    public var bundleId: String
    public var appPath: String
    public var enabled: Bool
    public var allowSend: Bool
    public var supportsWorkspace: Bool
    public var disabledReason: String
    public var cost: Double
    public var speed: Double
    public var supportsVision: Bool
    public var skills: [String: Double]
    public var newChat: GuiNewChat
    public var input: GuiInputSpec
    public var send: GuiSendSpec
    public var mode: GuiModeSpec?
    public var completion: GuiCompletionSpec

    public init(
        id: String,
        displayName: String,
        bundleId: String,
        appPath: String,
        enabled: Bool,
        allowSend: Bool,
        supportsWorkspace: Bool,
        disabledReason: String,
        cost: Double,
        speed: Double,
        supportsVision: Bool,
        skills: [String: Double],
        newChat: GuiNewChat,
        input: GuiInputSpec,
        send: GuiSendSpec,
        mode: GuiModeSpec? = nil,
        completion: GuiCompletionSpec
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleId = bundleId
        self.appPath = appPath
        self.enabled = enabled
        self.allowSend = allowSend
        self.supportsWorkspace = supportsWorkspace
        self.disabledReason = disabledReason
        self.cost = cost
        self.speed = speed
        self.supportsVision = supportsVision
        self.skills = skills
        self.newChat = newChat
        self.input = input
        self.send = send
        self.mode = mode
        self.completion = completion
    }
}

public struct GuiClientFile: Codable, Equatable, Sendable {
    public var clients: [GuiClientProfile]
}

public enum GuiClientCatalog {
    public static func load(from data: Data) throws -> [GuiClientProfile] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(GuiClientFile.self, from: data).clients
    }

    /// Compiled-in selectors. This never touches `Bundle.module`.
    public static func embedded() -> [GuiClientProfile] {
        (try? load(from: Data(BundledClients.json.utf8))) ?? []
    }

    /// `~/Library/Application Support/AIStage/clients.json` when it parses, otherwise the embedded list.
    public static func bundled(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [GuiClientProfile] {
        let override = ConfigStore.directoryURL(home: home).appendingPathComponent("clients.json")
        if let data = try? Data(contentsOf: override),
           let clients = try? load(from: data),
           !clients.isEmpty {
            return clients
        }
        return embedded()
    }

    public static func named(_ id: String) -> GuiClientProfile? {
        bundled().first { $0.id == id }
    }
}
