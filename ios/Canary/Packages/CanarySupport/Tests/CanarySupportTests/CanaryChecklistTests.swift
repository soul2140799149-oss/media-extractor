import Testing
@testable import CanarySupport

@Test func checklistContainsEveryCapabilityExactlyOnce() {
    let checklist = CanaryChecklist()
    #expect(checklist.checks.map(\.id) == CanaryCheckID.allCases)
    #expect(Set(checklist.checks.map(\.id)).count == CanaryCheckID.allCases.count)
}

@Test func updatingOneCapabilityDoesNotChangeAnother() {
    var checklist = CanaryChecklist()
    checklist.set(.passed("ok"), for: .httpsRequest)

    #expect(checklist.status(for: .httpsRequest) == .passed("ok"))
    #expect(checklist.status(for: .saveVideo) == .pending)
}
