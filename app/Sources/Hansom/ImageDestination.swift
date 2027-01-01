import AppKit

/// Explicit actions on the preview. Any site that accepts pasted images can use Copy Image.
enum ImageDestination: String {
    case hansom = "Hansom", lens = "Google Lens", chatGPT = "ChatGPT", claude = "Claude", googleAI = "Google AI Mode", clipboard = "Copy Image"

    static let chats: [Self] = [.chatGPT, .claude, .googleAI]

    var chatURL: URL? {
        switch self {
        case .chatGPT: URL(string: "https://chatgpt.com/")
        case .claude: URL(string: "https://claude.ai/new")
        case .googleAI: URL(string: "https://www.google.com/aimode")
        case .hansom, .lens, .clipboard: nil
        }
    }

    static func copy(jpeg: Data, to board: NSPasteboard = .general) throws {
        guard let bitmap = NSBitmapImageRep(data: jpeg), let png = bitmap.representation(using: .png, properties: [:]) else {
            throw Refused("Couldn’t copy the preview. Select the image again.")
        }
        let item = NSPasteboardItem()
        guard item.setData(png, forType: .png) else { throw Refused("Couldn’t copy the image.") }
        for type in Insert.passing { item.setString("", forType: type) }
        _ = board.prepareForNewContents(with: .currentHostOnly)
        guard board.writeObjects([item]) else { throw Refused("Couldn’t write the image to the clipboard.") }
    }
}
