//
// Copyright © 2025 Anonyome Labs, Inc. All rights reserved.
//
// SPDX-License-Identifier: Apache-2.0
//
import XCTest
import Amplify
import AWSCognitoAuthPlugin
import SudoLogging
@testable import SudoUser

final class DefaultAuthenticationWorkerTests: XCTestCase {

    var authPlugin: AWSAuthPluginAdapterMock!
    var errorTransformerSpy: SudoUserClientErrorTransformerSpy = SudoUserClientErrorTransformerSpy()
    var instance: DefaultAuthenticationWorker!

    override func setUp() async throws {
        authPlugin = AWSAuthPluginAdapterMock()
        instance = DefaultAuthenticationWorker(
            keyManager: MockKeyManager(),
            authPlugin: authPlugin,
            passwordGenerator: DefaultPasswordGenerator(),
            logger: Logger.sudoUserLogger,
            errorTransformer: errorTransformerSpy
            )
    }

    func testFetchAuthTokensReturnsAuthSessionWhenSignedIn() async throws {
        authPlugin.authSession.isSignedIn = true
        let tokens = try await instance.fetchAuthTokens(forceRefresh: true)
        XCTAssertEqual(tokens.idToken, try authPlugin.authSession.userPoolTokensResult.get().idToken)
        XCTAssertEqual(tokens.accessToken, try authPlugin.authSession.userPoolTokensResult.get().accessToken)
        XCTAssertEqual(tokens.refreshToken, try authPlugin.authSession.userPoolTokensResult.get().refreshToken)
    }

    func testFetchAuthTokens_authSessionFailure_throwsError() async throws {
        authPlugin.fetchAuthSessionError = SudoUserClientError.alreadyRegistered // any error
        do {
            _ = try await instance.fetchAuthTokens(forceRefresh: true)
            XCTFail("should not run")
        } catch {
            XCTAssertEqual(
                errorTransformerSpy.tranformInput?.localizedDescription,
                SudoUserClientError.alreadyRegistered.localizedDescription
            )
            XCTAssertEqual(errorTransformerSpy.transformCallCount, 1)
        }
    }

    func testFetchAuthTokens_userPoolTokensResult_transformsError() async throws {
        authPlugin.authSession.isSignedIn = true
        let expectedError = AuthError.service("no phone", "no secret", nil)
        authPlugin.authSession.userPoolTokensResult = .failure(expectedError)
        do {
            _ = try await instance.fetchAuthTokens(forceRefresh: true)
            XCTFail("should not run")
        } catch {
            XCTAssertEqual(
                errorTransformerSpy.tranformInput?.localizedDescription,
                expectedError.localizedDescription
            )
            XCTAssertEqual(errorTransformerSpy.transformCallCount, 1)
        }
    }

    // MARK: - Sign out

    private let invalidStateError = AuthError.invalidState("Auth State not in a valid state", "recovery", nil)

    func testSignOutLocally_invalidStateWhenNotSignedIn_succeeds() async throws {
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(invalidStateError)
        authPlugin.authSession.isSignedIn = false
        try await instance.signOutLocally()
    }

    func testSignOut_invalidStateWhenNotSignedIn_succeeds() async throws {
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(invalidStateError)
        authPlugin.authSession.isSignedIn = false
        try await instance.signOut()
    }

    func testSignOut_invalidStateWhenSignedIn_throwsError() async throws {
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(invalidStateError)
        authPlugin.authSession.isSignedIn = true
        do {
            try await instance.signOut()
            XCTFail("should not run")
        } catch {
            XCTAssertEqual(errorTransformerSpy.tranformInput?.localizedDescription, invalidStateError.localizedDescription)
        }
    }

    func testSignOut_otherFailureWhenNotSignedIn_throwsError() async throws {
        let expectedError = AuthError.service("revoke failed", "recovery", nil)
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(expectedError)
        authPlugin.authSession.isSignedIn = false
        do {
            try await instance.signOut()
            XCTFail("should not run")
        } catch {
            XCTAssertEqual(errorTransformerSpy.tranformInput?.localizedDescription, expectedError.localizedDescription)
        }
    }

    // MARK: - Sign in

    private let fssoParameters: [String: Any] = [
        Constants.AuthenticationParameter.challengeType: "FSSO",
        Constants.AuthenticationParameter.answer: "answer"
    ]

    func testSignIn_afterInterruptedSignIn_succeeds() async throws {
        // An earlier sign in failed at the challenge, so Amplify rejects the sign out done before sign in.
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(invalidStateError)
        authPlugin.authSession.isSignedIn = false
        authPlugin.signInResult = .success(AuthSignInResult(nextStep: .confirmSignInWithCustomChallenge([:])))
        authPlugin.confirmSignInResult = .success(.mockSignedIn())
        authPlugin.confirmSignInHandler = { [authPlugin] in authPlugin?.authSession.isSignedIn = true }

        let tokens = try await instance.signIn(uid: "uid", parameters: fssoParameters)

        XCTAssertEqual(authPlugin.signOutCallCount, 1)
        XCTAssertEqual(tokens.idToken, try authPlugin.authSession.userPoolTokensResult.get().idToken)
    }

    func testSignIn_challengeRejected_throwsErrorAndAllowsRetry() async throws {
        authPlugin.authSession.isSignedIn = false
        authPlugin.signInResult = .success(AuthSignInResult(nextStep: .confirmSignInWithCustomChallenge([:])))
        authPlugin.confirmSignInResult = .failure(AuthError.notAuthorized("User is disabled.", "recovery", nil))
        do {
            _ = try await instance.signIn(uid: "uid", parameters: fssoParameters)
            XCTFail("should not run")
        } catch {
            guard case SudoUserClientError.notAuthorized = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }

        // Amplify is now part way through the failed sign in, so sign out reports an invalid state.
        authPlugin.signOutResult = AWSCognitoSignOutResult.failed(invalidStateError)
        authPlugin.confirmSignInResult = .success(.mockSignedIn())
        authPlugin.confirmSignInHandler = { [authPlugin] in authPlugin?.authSession.isSignedIn = true }

        _ = try await instance.signIn(uid: "uid", parameters: fssoParameters)
    }
}
