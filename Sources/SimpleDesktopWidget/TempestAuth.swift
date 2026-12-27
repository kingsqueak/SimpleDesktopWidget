// SPDX-License-Identifier: GPL-3.0-or-later
// SPDX-FileCopyrightText: 2026 KC2RGW Chris

import AppKit
import AuthenticationServices
import CryptoKit
import Foundation
import Security

/// OAuth 2.0 sign-in for the Tempest API: authorization code with PKCE, the flow WeatherFlow
/// documents for apps that can't keep a client secret. The password is only ever typed
/// into tempestwx.com, in the system's sign-in window; the app gets an access token.
/// https://weatherflow.github.io/Tempest/api/oauth.html
@MainActor
final class TempestAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let callbackScheme = "simpledesktopwidget"
    /// Has to be registered, exactly like this, with the client ID.
    static let redirectURI = "simpledesktopwidget://tempest"
    static let developersPage = URL(string: "https://tempestwx.com/developers/")!

    private static let authorizeURL = "https://tempestwx.com/authorize.html"
    private static let tokenURL = URL(string: "https://swd.weatherflow.com/id/oauth2/token")!

    struct Token: Codable, Equatable {
        var access: String
        /// WeatherFlow doesn't document these two; used if the server sends them.
        var refresh: String?
        var expires: Date?
    }

    struct AuthError: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible } ?? ASPresentationAnchor()
    }

    /// Returns nil if the user closed the sign-in window.
    func signIn(clientID: String) async throws -> Token? {
        let verifier = Self.randomString(bytes: 48)
        let state = Self.randomString(bytes: 16)
        let url = Self.authorizationURL(clientID: clientID, state: state, challenge: Self.challenge(for: verifier))

        let callback: URL? = try await withCheckedThrowingContinuation { cont in
            let s = ASWebAuthenticationSession(url: url, callback: .customScheme(Self.callbackScheme)) { @Sendable url, error in
                if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
                    cont.resume(returning: nil)
                } else if let error {
                    cont.resume(throwing: error)
                } else {
                    cont.resume(returning: url)
                }
            }
            s.presentationContextProvider = self
            session = s
            // If start() fails the completion handler is still called, with the reason.
            s.start()
        }
        session = nil
        guard let callback else { return nil }
        let code = try Self.code(from: callback, state: state)
        return try await Self.requestToken([
            "grant_type": "authorization_code", "client_id": clientID,
            "code": code, "code_verifier": verifier,
        ])
    }

    static func refresh(_ token: String, clientID: String) async throws -> Token {
        var t = try await requestToken(["grant_type": "refresh_token", "client_id": clientID, "refresh_token": token])
        if t.refresh == nil { t.refresh = token }
        return t
    }

    // MARK: Pieces of the flow

    static func authorizationURL(clientID: String, state: String, challenge: String) -> URL {
        var c = URLComponents(string: authorizeURL)!
        c.percentEncodedQuery = form([
            "client_id": clientID, "response_type": "code", "redirect_uri": redirectURI,
            "code_challenge": challenge, "code_challenge_method": "S256", "state": state,
        ])
        return c.url!
    }

    static func code(from callback: URL, state: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ n: String) -> String? { items.first { $0.name == n }?.value }
        if let e = item("error_description") ?? item("error") { throw AuthError(text: "Tempest: \(e)") }
        guard item("state") == state else { throw AuthError(text: "The sign-in reply didn't match the request. Try again.") }
        guard let code = item("code"), !code.isEmpty else { throw AuthError(text: "Tempest didn't return a sign-in code") }
        return code
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func randomString(bytes: Int) -> String {
        var g = SystemRandomNumberGenerator()        // cryptographically secure on macOS
        return base64URL(Data((0..<bytes).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }

    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func form(_ fields: [String: String]) -> String {
        let ok = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: ok) ?? "")" }
            .joined(separator: "&")
    }

    private static func requestToken(_ fields: [String: String]) async throws -> Token {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data(form(fields).utf8)
        let (data, resp) = try await TempestModel.session.data(for: req)
        return try token(from: data, status: (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func token(from data: Data, status: Int) throws -> Token {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard status == 200, let access = obj["access_token"] as? String, !access.isEmpty else {
            throw AuthError(text: "Tempest sign-in: \((obj["error_description"] as? String) ?? "HTTP \(status)")")
        }
        let life = (obj["expires_in"] as? NSNumber)?.doubleValue
        return Token(access: access, refresh: obj["refresh_token"] as? String,
                     expires: life.flatMap { $0 > 0 ? Date().addingTimeInterval($0) : nil })
    }

    // MARK: Keychain

    private static let keychainItem: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.kingsqueak.SimpleDesktopWidget.tempest",
        kSecAttrAccount as String: "oauth",
    ]

    static func loadToken() -> Token? {
        var q = keychainItem
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Token.self, from: d)
    }

    /// Saves the token, or deletes the saved one when nil. False if the Keychain refused.
    @discardableResult
    static func storeToken(_ token: Token?) -> Bool {
        guard let token, let data = try? JSONEncoder().encode(token) else {
            let s = SecItemDelete(keychainItem as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        let update = SecItemUpdate(keychainItem as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = keychainItem
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "SimpleDesktopWidget Tempest sign-in"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
