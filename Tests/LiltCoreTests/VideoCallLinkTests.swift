import Foundation
import Testing
@testable import LiltCore

@Suite("Video call links")
struct VideoCallLinkTests {
    private func provider(_ text: String) -> VideoCallLink.Provider? {
        VideoCallLink.find(in: [text])?.provider
    }

    @Test func zoom() {
        #expect(provider("https://us02web.zoom.us/j/81234567890?pwd=abc") == .zoom)
        #expect(provider("https://zoom.us/my/alex") == .zoom)
        #expect(provider("https://acme.zoomgov.com/j/1612345678") == .zoom)
        #expect(provider("zoommtg://zoom.us/join?confno=81234567890") == .zoom)
    }

    @Test func googleMeet() {
        #expect(provider("https://meet.google.com/abc-defg-hij") == .googleMeet)
        #expect(provider("meet.google.com/abc-defg-hij?authuser=0") == .googleMeet)
    }

    @Test func teams() {
        #expect(provider("https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0?context=%7b%7d") == .teams)
        #expect(provider("https://teams.live.com/meet/9876543210") == .teams)
        #expect(provider("msteams://teams.microsoft.com/l/meetup-join/abc") == .teams)
    }

    @Test func webex() {
        #expect(provider("https://acme.webex.com/meet/alex") == .webex)
        #expect(provider("https://acme.webex.com/acme/j.php?MTID=m123") == .webex)
    }

    @Test func faceTime() {
        #expect(provider("https://facetime.apple.com/join#v=1&p=abc&k=def") == .faceTime)
    }

    @Test func linksInsideNotes() {
        let notes = """
        Hi all,
        Agenda: roadmap review.

        Join Zoom Meeting: <https://us06web.zoom.us/j/85550001111?pwd=xyz>.
        Meeting ID: 855 5000 1111
        """
        let link = VideoCallLink.find(in: [nil, "Room 4", notes])
        #expect(link?.provider == .zoom)
        #expect(link?.url.absoluteString == "https://us06web.zoom.us/j/85550001111?pwd=xyz")
        // Trailing sentence punctuation is not part of the link.
        #expect(VideoCallLink.find(in: ["Call: https://meet.google.com/abc-defg-hij."])?.url.absoluteString
            == "https://meet.google.com/abc-defg-hij")
    }

    @Test func outlookSafeLinksAreUnwrapped() {
        let wrapped = "https://nam12.safelinks.protection.outlook.com/?url=https%3A%2F%2Fteams.microsoft.com%2Fl%2Fmeetup-join%2Fabc&data=05"
        #expect(provider("Join: \(wrapped)") == .teams)
    }

    /// A forwarded invitation can be wrapped again on its way through another organisation.
    @Test func aLinkWrappedMoreThanOnceIsUnwrapped() {
        var link = "https://zoom.us/j/81234567890"
        for _ in 0..<3 {
            let encoded = link.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
            link = "https://nam12.safelinks.protection.outlook.com/?url=\(encoded)&data=05"
        }
        #expect(VideoCallLink.find(in: ["Join: \(link)"])?.url.absoluteString == "https://zoom.us/j/81234567890")
    }

    /// Whoever sends an invitation chooses how deeply its links are wrapped.
    @Test func endlessWrappingIsNotFollowed() {
        let wrapped = String(repeating: "https://safelinks.protection.outlook.com/?url=", count: 5_000) + "https://zoom.us/j/1"
        #expect(VideoCallLink.find(in: [wrapped]) == nil)
        // The next link in the same notes is still found.
        #expect(VideoCallLink.find(in: ["\(wrapped) https://meet.google.com/abc-defg-hij"])?.provider == .googleMeet)
    }

    @Test func theEventURLComesFirstThenLocationThenNotes() {
        let link = VideoCallLink.find(in: ["https://meet.google.com/abc-defg-hij", "https://zoom.us/j/1", "https://acme.webex.com/meet/x"])
        #expect(link?.provider == .googleMeet)
        #expect(VideoCallLink.find(in: [nil, "https://zoom.us/j/1", "https://acme.webex.com/meet/x"])?.provider == .zoom)
        // Within one text, the first link in reading order.
        #expect(provider("Backup https://acme.webex.com/meet/x or https://zoom.us/j/1") == .webex)
    }

    @Test func ordinaryURLsDoNotMatch() {
        for text in [
            "https://example.com/meeting",
            "https://zoom.us/pricing",
            "https://zoom.us",
            "https://notzoom.us/j/123",
            "https://zoom.us.example.com/j/123",
            "https://meet.google.com/",
            "https://meet.google.com/landing",
            "https://www.google.com/search?q=meet.google.com",
            "https://teams.microsoft.com/v2/",
            "https://www.webex.com/pricing/index.html",
            "https://www.apple.com/facetime/",
            "Lunch at the zoo, 12:30. Bring notes.",
            "mailto:alex@zoom.us",
            "alex@meet.google.com/abc-defg-hij",
        ] {
            #expect(VideoCallLink.find(in: [text]) == nil, "\(text)")
        }
        #expect(VideoCallLink.find(in: []) == nil)
        #expect(VideoCallLink.find(in: [nil, nil]) == nil)
    }
}

@Suite("Teams links")
struct TeamsLinkTests {
    private let chat = "msteams://teams.microsoft.com/l/chat/0/0?users=alex@example.com"
    private let meeting = "https://teams.microsoft.com/l/meetup-join/19%3ameeting_abc%40thread.v2/0"

    @Test func chatsChannelsAndFilesAreNotCalls() {
        for text in [
            chat,
            "msteams:/l/chat/0/0?users=alex@example.com",
            "https://teams.microsoft.com/l/chat/0/0?users=alex@example.com",
            "https://teams.microsoft.com/l/channel/19%3aabc%40thread.tacv2/General",
            "https://teams.microsoft.com/l/team/19%3aabc%40thread.tacv2/conversations",
            "https://teams.microsoft.com/l/file/ABC?tenantId=1",
            "msteams://teams.microsoft.com/",
        ] {
            #expect(VideoCallLink.find(in: [text]) == nil, "\(text)")
        }
    }

    @Test func aChatLinkBeforeAMeetingLinkIsPassedOver() {
        let notes = "Questions? Chat with me: \(chat)\nJoin the meeting: \(meeting)"
        let link = VideoCallLink.find(in: [notes])
        #expect(link?.provider == .teams)
        #expect(link?.url.absoluteString == meeting)
        // Across fields too: a chat link in the event's URL does not hide the meeting in its notes.
        #expect(VideoCallLink.find(in: [chat, "Room 2", notes])?.url.absoluteString == meeting)
    }

    @Test func meetingsInTheAppScheme() {
        #expect(VideoCallLink.find(in: ["msteams:/l/meetup-join/19%3ameeting_abc%40thread.v2/0"])?.provider == .teams)
        #expect(VideoCallLink.find(in: ["msteams://teams.microsoft.com/l/meetup-join/abc"])?.provider == .teams)
        #expect(VideoCallLink.find(in: ["https://teams.microsoft.com/meet/2345678901?p=abc"])?.provider == .teams)
    }
}

@Suite("Zoom links")
struct ZoomLinkTests {
    private let meeting = "https://us02web.zoom.us/j/81234567890?pwd=abc"

    @Test func meetingJoinsCount() {
        for text in [
            "zoommtg://zoom.us/join?action=join&confno=81234567890&pwd=abc",
            "zoomus://us02web.zoom.us/join?confno=81234567890",
            "zoommtg://zoom.us/j/81234567890",
            "zoommtg://zoom.us/my/alex.rivera",
            meeting,
            "https://zoom.us/my/alex",
            "https://zoom.us/w/91234567890?tk=abc",
            "https://zoom.us/wc/join/81234567890",
            "https://zoom.us/join?confno=81234567890",
            "https://acme.zoomgov.com/j/1612345678",
        ] {
            #expect(VideoCallLink.find(in: [text])?.provider == .zoom, "\(text)")
        }
    }

    @Test func otherZoomDestinationsDoNot() {
        for text in [
            "zoommtg://zoom.us/",
            "zoommtg://zoom.us/start?confno=81234567890",
            "zoommtg://zoom.us/join",
            "zoommtg://zoom.us/join?confno=",
            "zoomus://zoom.us/chat?jid=alex@xmpp.zoom.us",
            "zoommtg://zoom.us/j/",
            "https://zoom.us/join",
            "https://zoom.us/s/81234567890?zak=abc",
            "https://zoom.us/signin",
            "https://zoom.us/j/",
            "https://zoom.us/my/",
            "https://zoom.us/meeting/schedule",
            "https://zoom.us/rec/share/abc",
        ] {
            #expect(VideoCallLink.find(in: [text]) == nil, "\(text)")
        }
    }

    @Test func aNonMeetingZoomLinkBeforeAMeetingIsPassedOver() {
        let notes = "Open Zoom: zoommtg://zoom.us/ or sign in at https://zoom.us/signin\nJoin: \(meeting)"
        #expect(VideoCallLink.find(in: [notes])?.url.absoluteString == meeting)
        #expect(VideoCallLink.find(in: ["zoommtg://zoom.us/start?confno=1", "Room 2", notes])?.url.absoluteString == meeting)
    }
}
