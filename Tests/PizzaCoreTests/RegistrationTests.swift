// SPDX-License-Identifier: MPL-2.0
import XCTest
@testable import PizzaCore

final class RegistrationTests: XCTestCase {
    private func row(_ level: String, ended: String = "0", reason: String = "manualChargeLimit") -> String {
        "{Terminated = \(ended); chargeSocLimitReason = \(reason); chargeSocLimitSoc = \(level);}"
    }
    private func registrations(_ rows: String...) -> String {
        "Battery level limits:\n(\n" + rows.joined(separator:",\n") + "\n)\n"
    }

    func testExplicitEmptyResponseIsDifferentFromMissingOutput() {
        XCTAssertEqual(PowerRegistration.parse(" \nNo battery level limits set\r\n"), .none)
        for raw in ["", "No battery level limits set\nwarning", "Battery level limits: ()", "unavailable"] {
            XCTAssertEqual(PowerRegistration.parse(raw), .unknown)
        }
    }

    func testTwoActiveOwnersCanAgreeWithNewFields() {
        let fixture = """
        Battery level limits:
        (
            {
                Terminated = 0;
                chargeSocLimitDrain = 1;
                chargeSocLimitIsEOC = 1;
                chargeSocLimitNoChargeToFull = 0;
                chargeSocLimitOwner = 206;
                chargeSocLimitReason = manualChargeLimit;
                chargeSocLimitSoc = 85;
            },
            {
                chargeSocLimitSoc = 85;
                futureField = extra;
                chargeSocLimitOwner = 0;
                chargeSocLimitReason = manualChargeLimit;
                Terminated = 0;
            }
        )
        """
        XCTAssertEqual(PowerRegistration.parse(fixture), .limit(85))
    }

    func testTerminatedPoliciesDoNotOverrideLiveManualLimit() {
        XCTAssertEqual(PowerRegistration.parse(registrations(row("80", ended:"1"))), .none)
        XCTAssertEqual(PowerRegistration.parse(registrations(row("60"), row("80", ended:"1"))), .limit(60))
        XCTAssertEqual(PowerRegistration.parse(registrations(row("65",reason:"\"manualChargeLimit\""))), .limit(65))
    }

    func testConflictingActivePoliciesAreNeverResolvedByOrdering() {
        let optimized = row("80",reason:"optimizedChargeLimit")
        XCTAssertEqual(PowerRegistration.parse(registrations(optimized)), .unknown)
        for raw in [registrations(row("60"),row("80")), registrations(row("80"),row("60")),
                    registrations(optimized,row("80")), registrations(row("65"),optimized)] {
            XCTAssertEqual(PowerRegistration.parse(raw), .ambiguous)
        }
    }

    func testMalformedNumbersAndDuplicateFieldsAreRejected() {
        for value in ["-1","0","1.5","101","080","80%","80; chargeSocLimitSoc = 80","80; Terminated = 0"] {
            XCTAssertEqual(PowerRegistration.parse(registrations(row(value))), .unknown, value)
        }
        XCTAssertEqual(PowerRegistration.parse(registrations(row("80",ended:"2"))), .unknown)
    }

    func testPartialOrContaminatedOutputCannotLookValid() {
        let valid = registrations(row("80"))
        let missingReason = "{Terminated=0; chargeSocLimitSoc=80;}"
        let missingFlag = "{chargeSocLimitReason=manualChargeLimit; chargeSocLimitSoc=80;}"
        for raw in [registrations(missingReason), registrations(missingFlag), registrations(row("80"),missingFlag),
                    String(valid.dropLast(2)), valid + "error", "warning " + valid, valid + valid,
                    valid + String(repeating: " ", count:65536)] {
            XCTAssertEqual(PowerRegistration.parse(raw), .unknown)
        }
    }
}
