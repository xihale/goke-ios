import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import Testing
@testable import GokeCore

@Suite("CampusErrorPresentation")
struct CampusErrorPresentationTests {
    @Test("jxfwErrorMessage omits raw exception text on .network and preserves protocol errors")
    func jxfwErrorMessageFormatting() {
        let rawDns = "Cannot find host authserver.gdut.edu.cn (NSURLErrorDomain -1003)"
        let netErr = JxfwError(rawDns, kind: .network)
        let msg = CampusErrorPresentation.jxfwErrorMessage(netErr)
        #expect(msg == CampusErrorPresentation.plainNetworkMessage)
        #expect(!msg.contains("authserver.gdut.edu.cn"))
        #expect(!msg.contains("-1003"))

        let urlErr = URLError(.cannotFindHost)
        #expect(CampusErrorPresentation.jxfwErrorMessage(urlErr) == CampusErrorPresentation.plainNetworkMessage)

        let protoErr = JxfwError("HTML table layout changed", kind: .protocolError)
        #expect(CampusErrorPresentation.jxfwErrorMessage(protoErr) == "HTML table layout changed")
    }

    @Test("isUnexpectedJxfwError excludes .network and URLError while preserving .protocolError and .other")
    func unexpectedJxfwErrorClassification() {
        #expect(!CampusErrorPresentation.isUnexpectedJxfwError(JxfwError("offline", kind: .network)))
        #expect(!CampusErrorPresentation.isUnexpectedJxfwError(URLError(.notConnectedToInternet)))
        #expect(!CampusErrorPresentation.isUnexpectedJxfwError(URLError(.timedOut)))
        #expect(!CampusErrorPresentation.isUnexpectedJxfwError(JxfwError("bad password", kind: .credentials)))
        #expect(!CampusErrorPresentation.isUnexpectedJxfwError(JxfwError("session expired", kind: .session)))

        #expect(CampusErrorPresentation.isUnexpectedJxfwError(JxfwError("parse failed", kind: .protocolError)))
        #expect(CampusErrorPresentation.isUnexpectedJxfwError(JxfwError("unexpected bug", kind: .other)))
    }

    @Test("isUnexpectedBannerMessage hides copy button for network prefix and keeps it for unexpected errors")
    func bannerMessagePrefixClassification() {
        #expect(!CampusErrorPresentation.isUnexpectedBannerMessage(CampusErrorPresentation.plainNetworkMessage))
        #expect(!CampusErrorPresentation.isUnexpectedBannerMessage("网络连接失败（请检查校园网或 VPN）"))
        #expect(!CampusErrorPresentation.isUnexpectedBannerMessage("学号或密码错误：请检查"))
        #expect(CampusErrorPresentation.isUnexpectedBannerMessage("HTML table layout changed"))
        #expect(CampusErrorPresentation.isUnexpectedBannerMessage("HTTP 500 Internal Server Error"))
    }

    @Test("campusErrorMessage returns plain network guidance for secondary campus tools")
    func secondaryCampusToolsNetworkCopy() {
        #expect(
            CampusErrorPresentation.campusErrorMessage(RepairError("dns failed", kind: .network))
                == CampusErrorPresentation.plainNetworkMessage
        )
        #expect(
            CampusErrorPresentation.campusErrorMessage(ErkeError("timeout", kind: .network))
                == CampusErrorPresentation.plainNetworkMessage
        )
        #expect(
            CampusErrorPresentation.campusErrorMessage(WorkStudyError("offline", kind: .network))
                == CampusErrorPresentation.plainNetworkMessage
        )
        #expect(
            CampusErrorPresentation.campusErrorMessage(URLError(.notConnectedToInternet))
                == CampusErrorPresentation.plainNetworkMessage
        )
        #expect(
            CampusErrorPresentation.campusErrorMessage(RepairError("工单提交失败", kind: .protocolError))
                == "工单提交失败"
        )
    }
}
