import XCTest

@testable import Dayflow

final class HostedFlowTests: XCTestCase {
  typealias Engine = FlowDistractionAgent.Engine

  private func plan(_ plan: String, status: String = "active") -> DayflowEntitlement {
    DayflowEntitlement(
      plan: plan, status: status, source: "stripe", currentPeriodEnd: nil, stripeCustomerId: nil,
      stripeSubscriptionId: nil)
  }

  func testHostedChecksRequireExplicitConsent() throws {
    for tier in ["plus", "pro"] {
      for provider: LLMProviderID in [.gemini, .local, .openAICompatible] {
        let grant = try XCTUnwrap(
          HostedFlowConsent(userID: "first", provider: provider, entitlement: plan(tier)))
        XCTAssertNil(Engine.resolve(provider, request: grant, consent: nil))
        let route = Engine.resolve(provider, request: grant, consent: grant)
        XCTAssertEqual(route, .dayflow(grant))
        XCTAssertEqual(route?.checkPath, "/v1/dayflow/flow-check/hosted")
      }
    }
  }

  func testCannotReuseConsentAcrossAccountsOrProviders() throws {
    let first = try XCTUnwrap(
      HostedFlowConsent(userID: "a", provider: .local, entitlement: plan("plus")))
    let second = try XCTUnwrap(
      HostedFlowConsent(userID: "b", provider: .local, entitlement: plan("plus")))
    let gemini = try XCTUnwrap(
      HostedFlowConsent(userID: "a", provider: .gemini, entitlement: plan("plus")))
    XCTAssertNil(Engine.resolve(.local, request: second, consent: first))
    XCTAssertNil(Engine.resolve(.gemini, request: gemini, consent: first))
    XCTAssertNil(Engine.resolve(.local, request: nil, consent: first))
    XCTAssertNil(Engine.resolve(nil, request: first, consent: first))
  }

  func testNoOfferForInvalidOrExpiredPlans() {
    for entitlement in [DayflowEntitlement.free, plan("free"), plan("plus", status: "past_due")] {
      XCTAssertNil(HostedFlowConsent(userID: "a", provider: .local, entitlement: entitlement))
    }
    XCTAssertNil(HostedFlowConsent(userID: nil, provider: .local, entitlement: plan("plus")))
    XCTAssertNil(HostedFlowConsent(userID: "a", provider: nil, entitlement: plan("plus")))
  }

  func testExistingRoutesAreUnchanged() {
    XCTAssertEqual(Engine.resolve(.chatGPT, request: nil, consent: nil), .codex)
    XCTAssertEqual(Engine.resolve(.claude, request: nil, consent: nil), .claude)
    XCTAssertEqual(Engine.resolve(.dayflow, request: nil, consent: nil), .dayflow(nil))
    XCTAssertEqual(Engine.dayflow(nil).checkPath, "/v1/dayflow/flow-check")
    XCTAssertNil(Engine.codex.checkPath)
    XCTAssertNil(Engine.claude.checkPath)
    for provider: LLMProviderID in [.chatGPT, .claude, .dayflow] {
      XCTAssertNil(HostedFlowConsent(userID: "a", provider: provider, entitlement: plan("plus")))
    }
  }
}
