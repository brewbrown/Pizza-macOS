// SPDX-License-Identifier: MPL-2.0
import Foundation
import XCTest
@testable import PizzaCore

final class LiveUpdateTests: XCTestCase {
    let a=String(repeating:"a",count:40), b=String(repeating:"b",count:40)
    let c=String(repeating:"c",count:40)
    let id=UUID()
    var text:String { "\(a) \(b) \(c) \(id.uuidString) 48" }
    func testLowLimitRequiresExactBuildAndFirmwarePair() {
        XCTAssertTrue(ChargePlatform.accepts(build:"26C62",firmware:"mBoot-20457.61.4"))
        XCTAssertFalse(ChargePlatform.accepts(build:"26C63",firmware:"mBoot-20457.61.4"))
        XCTAssertFalse(ChargePlatform.accepts(build:"26C62",firmware:"mBoot-20457.61.5"))
        XCTAssertFalse(ChargePlatform.accepts(build:nil,firmware:"mBoot-20457.61.4"))
        XCTAssertFalse(ChargePlatform.accepts(build:"26C62",firmware:nil))
    }

    func testTicketBoundToBuildOwnerAndSession() throws {
        let ticket=try XCTUnwrap(UpdateTicket(text))
        XCTAssertEqual(ticket.text,text)
        var r=SessionReceipt(id:id,target:50,started:Date(),phase:.observing)
        r.protection=RecoveryScope(build:"26C62",firmware:"mBoot-20457.61.4",user:501,bootID:UUID())
        XCTAssertTrue(ticket.matches(base:a,current:b,build:47,receipt:r))
        XCTAssertFalse(ticket.matches(base:b,current:b,build:47,receipt:r))
        XCTAssertFalse(ticket.matches(base:a,current:a,build:47,receipt:r))
        XCTAssertFalse(ticket.matches(base:a,current:b,build:48,receipt:r))
        XCTAssertFalse(UpdateTicket(text.replacingOccurrences(of:id.uuidString,with:UUID().uuidString))!.matches(base:a,current:b,build:47,receipt:r))
        r.recoveryIssued=true
        XCTAssertFalse(ticket.matches(base:a,current:b,build:47,receipt:r))
        r.recoveryIssued=nil
        for phase:SessionReceipt.Phase in [.restoring,.pending,.active,.external] {
            r.phase=phase
            XCTAssertFalse(ticket.matches(base:a,current:b,build:47,receipt:r))
        }
    }
    func testRejectMalformedAndSelfAuthorization() {
        for bad in [text+" ",text+"\n",text+" 49",text.replacingOccurrences(of:c,with:b),
                    text.replacingOccurrences(of:a,with:"x"),text.replacingOccurrences(of:c,with:a)] {
            XCTAssertNil(UpdateTicket(bad))
        }
    }
    func testNoRenewalOrSessionChangeDuringHandoff() throws {
        let t=try XCTUnwrap(UpdateTicket(text)), now=Date()
        let offer=UpdateOffer(t,uptime:1,date:now)
        XCTAssertTrue(offer.valid(t,uptime:6,date:now.addingTimeInterval(5)))
        XCTAssertFalse(offer.valid(t,uptime:31,date:now.addingTimeInterval(30)))
        XCTAssertFalse(offer.valid(t,uptime:1,date:now.addingTimeInterval(60)))
        XCTAssertFalse(offer.valid(nil,uptime:1,date:now))
        XCTAssertFalse(offer.valid(UpdateTicket(text+"1"),uptime:1,date:now))
        for op in [UpdateRequest.offer,.claim,.cancel] { XCTAssertNil(PizzaAction.decode(UInt8(op.rawValue))) }
    }
}
