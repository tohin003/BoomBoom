import XCTest

/// The accounts, signed out as the simulator is: the account sheet offers the sign-in and can be reached from every tab,
/// its row opens Google's sheet, and giving up leaves no empty account behind, now and after a relaunch.
/// Nothing is typed into Google's page: a real sign-in cannot be automated, and is checked on the phone.
@MainActor
final class AccountsUITests: BoomUITestCase {
    /// Settings signed out: the one "Sign in" row, under "Account", and nothing about other accounts.
    func testSettingsOffersSignIn() {
        launch(["-BoomStart", "settings"])
        expect(accountSheet, "Settings", timeout: 10)
        expectSignedOutLook("Settings at launch")
        checkpoint("settings signed out")

        // Its sign-in row opens Google's page; Cancel closes it and Settings looks as before.
        any("settings.signIn").firstMatch.tap()
        expectSignInSheet()
        app.buttons["Cancel"].tap()
        expectGone(app.navigationBars["Sign in with Google"], "the sign-in sheet after Cancel")
        expectSignedOutLook("Settings after Cancel")
        checkpoint("settings after cancel")
    }

    /// The account sheet's "Sign in" opens the sign-in sheet over it, and Cancel leaves no account (or empty profile)
    /// behind, in this run and after a relaunch.
    func testAccountSheetOpensSignInAndCancelLeavesNothing() {
        launch()
        expect(any("shelf.header").firstMatch, "Home", timeout: network)
        let button = expect(any("topbar.account").firstMatch, "Home's account button", timeout: 10)
        XCTAssertEqual(button.label, "Account and settings")
        button.tap()
        expect(accountSheet, "the account sheet", timeout: 10)
        expectSignedOutLook("the account sheet")
        checkpoint("account sheet signed out")
        any("settings.signIn").firstMatch.tap()
        expectSignInSheet()
        app.buttons["Cancel"].tap()
        expectGone(app.navigationBars["Sign in with Google"], "the sign-in sheet after Cancel")

        // Still signed out, on the account sheet. Swiping the sign-in away is giving up too.
        any("settings.signIn").firstMatch.tap()
        expectSignInSheet()
        app.navigationBars["Sign in with Google"].swipeDown(velocity: .fast)
        if app.navigationBars["Sign in with Google"].exists { app.buttons["Cancel"].tap() }
        expectGone(app.navigationBars["Sign in with Google"], "the sign-in sheet after a swipe down")
        expectSignedOutLook("the account sheet after giving up")
        checkpoint("account sheet after giving up")

        // A relaunch, straight onto Settings: the same signed-out look.
        app.terminate()
        launch(["-BoomStart", "settings"])
        expect(accountSheet, "the account sheet after a relaunch", timeout: 10)
        expectSignedOutLook("the account sheet after a relaunch")
        checkpoint("settings after relaunch")
    }

    /// The account sheet can be reached without an account, from Home, Explore and Library, and Done goes back there. (The sound,
    /// the cache, downloads and the diagnostic log live in it. Search opens its field at once, with no account button.)
    func testSettingsIsReachableSignedOut() {
        launch()
        expect(any("shelf.header").firstMatch, "Home", timeout: network)
        for name in ["Home", "Explore", "Library"] {
            tab(name).tap()
            firstHittable(any("topbar.account"), timeout: 10).tap()
            expect(accountSheet, "the account sheet from \(name)", timeout: 10)
            expectSignedOutLook("the account sheet from \(name)")
            checkpoint("account sheet from \(name)")
            app.buttons["account.done"].tap()
            expectGone(accountSheet, "the account sheet after Done")
            XCTAssertTrue(tab(name).isSelected, "still on \(name)")
        }
    }

    // MARK: Pieces

    private var accountSheet: XCUIElement { app.navigationBars["Account and settings"] }

    /// The signed-out look: the "Account" header with the sign-in row, no account rows, nothing to add.
    private func expectSignedOutLook(_ moment: String, file: StaticString = #filePath, line: UInt = #line) {
        expect(any("settings.signIn").firstMatch, "the sign-in row (\(moment))", file: file, line: line)
        XCTAssertTrue(app.staticTexts["Account"].exists, "the section is called Account (\(moment))", file: file, line: line)
        XCTAssertFalse(app.staticTexts["Accounts"].exists, "no Accounts list (\(moment))", file: file, line: line)
        XCTAssertFalse(any("settings.account").firstMatch.exists, "no account rows (\(moment))", file: file, line: line)
        XCTAssertFalse(any("settings.addAccount").firstMatch.exists, "no Add another account (\(moment))",
                       file: file, line: line)
    }

    private func expectSignInSheet() {
        expect(app.navigationBars["Sign in with Google"], "the sign-in sheet")
        expect(app.webViews.firstMatch, "the sign-in page", timeout: network)
        pause(2)
        checkpoint("sign-in sheet")
    }
}
