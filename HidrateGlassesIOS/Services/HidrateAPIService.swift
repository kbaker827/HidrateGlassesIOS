import Foundation
import AuthenticationServices
import Security
import CommonCrypto

// MARK: - API Errors

enum APIError: LocalizedError {
    case notAuthenticated
    case invalidResponse(Int)
    case decodingFailed(String)
    case networkError(Error)
    case tokenRefreshFailed
    case oauthCancelled

    var errorDescription: String? {
        switch self {
        case .notAuthenticated:          return "Not authenticated. Please log in."
        case .invalidResponse(let code): return "Server returned HTTP \(code)."
        case .decodingFailed(let msg):   return "Decode error: \(msg)"
        case .networkError(let e):       return e.localizedDescription
        case .tokenRefreshFailed:        return "Session expired. Please log in again."
        case .oauthCancelled:            return "Login was cancelled."
        }
    }
}

// MARK: - API Models

struct APIUser: Codable {
    let id: String
    let email: String
    let name: String
}

struct APIHydrationEvent: Codable {
    let id: String
    let amount: Float           // oz
    let timestamp: String       // ISO8601
}

struct APIGoal: Codable {
    let id: String
    let dailyGoalOz: Float

    enum CodingKeys: String, CodingKey {
        case id
        case dailyGoalOz = "daily_goal_oz"
    }
}

struct OAuthTokenResponse: Codable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int

    enum CodingKeys: String, CodingKey {
        case accessToken  = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn    = "expires_in"
    }
}

// MARK: - Keychain Helper

private enum KeychainKey {
    static let accessToken  = "com.hidrateglasses.accessToken"
    static let refreshToken = "com.hidrateglasses.refreshToken"
    static let expiry       = "com.hidrateglasses.tokenExpiry"
}

private func keychainSave(key: String, value: String) {
    let data = Data(value.utf8)
    let query: [CFString: Any] = [
        kSecClass:           kSecClassGenericPassword,
        kSecAttrAccount:     key,
        kSecValueData:       data,
        kSecAttrAccessible:  kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    ]
    SecItemDelete(query as CFDictionary)
    SecItemAdd(query as CFDictionary, nil)
}

private func keychainLoad(key: String) -> String? {
    let query: [CFString: Any] = [
        kSecClass:       kSecClassGenericPassword,
        kSecAttrAccount: key,
        kSecReturnData:  true,
        kSecMatchLimit:  kSecMatchLimitOne
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess, let data = result as? Data else { return nil }
    return String(data: data, encoding: .utf8)
}

private func keychainDelete(key: String) {
    let query: [CFString: Any] = [
        kSecClass:       kSecClassGenericPassword,
        kSecAttrAccount: key
    ]
    SecItemDelete(query as CFDictionary)
}

// MARK: - HidrateAPIService

@MainActor
final class HidrateAPIService: ObservableObject {

    // MARK: - Configuration (replace with your registered client ID)
    private let clientID    = "YOUR_HIDRATE_CLIENT_ID"
    private let redirectURI = "hidratepro://oauth/callback"
    private let baseURL     = URL(string: "https://api.hidratespark.com/v1")!
    private let authURL     = URL(string: "https://auth.hidratespark.com/oauth/authorize")!
    private let tokenURL    = URL(string: "https://auth.hidratespark.com/oauth/token")!

    // MARK: Published State
    @Published var isAuthenticated: Bool = false
    @Published var currentUser: APIUser?
    @Published var lastSyncDate: Date?

    // MARK: Private
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?

    private var codeVerifier: String?
    private var authSession: ASWebAuthenticationSession?

    // MARK: - Init

    init() {
        loadTokensFromKeychain()
    }

    // MARK: - Authentication

    /// Starts PKCE OAuth2 login flow using ASWebAuthenticationSession.
    func login(presentationAnchor: ASPresentationAnchor) async throws {
        let verifier = generateCodeVerifier()
        let challenge = generateCodeChallenge(from: verifier)
        codeVerifier = verifier

        var components = URLComponents(url: authURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "response_type",         value: "code"),
            URLQueryItem(name: "client_id",             value: clientID),
            URLQueryItem(name: "redirect_uri",          value: redirectURI),
            URLQueryItem(name: "scope",                 value: "read write"),
            URLQueryItem(name: "code_challenge",        value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state",                 value: UUID().uuidString)
        ]
        guard let authorizationURL = components.url else {
            throw APIError.oauthCancelled
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let webSession = ASWebAuthenticationSession(
                url: authorizationURL,
                callbackURLScheme: "hidratepro"
            ) { url, error in
                if let error = error {
                    if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        continuation.resume(throwing: APIError.oauthCancelled)
                    } else {
                        continuation.resume(throwing: APIError.networkError(error))
                    }
                } else if let url = url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(throwing: APIError.oauthCancelled)
                }
            }
            webSession.presentationContextProvider = PresentationAnchorProvider(anchor: presentationAnchor)
            webSession.prefersEphemeralWebBrowserSession = false
            self.authSession = webSession
            webSession.start()
        }

        guard
            let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
            let code = components.queryItems?.first(where: { $0.name == "code" })?.value
        else {
            throw APIError.oauthCancelled
        }

        try await exchangeCodeForToken(code: code)
    }

    func logout() {
        accessToken  = nil
        refreshToken = nil
        tokenExpiry  = nil
        currentUser  = nil
        isAuthenticated = false
        keychainDelete(key: KeychainKey.accessToken)
        keychainDelete(key: KeychainKey.refreshToken)
        keychainDelete(key: KeychainKey.expiry)
    }

    // MARK: - API Calls

    func fetchCurrentUser() async throws -> APIUser {
        let user: APIUser = try await get(path: "/user/me")
        currentUser = user
        return user
    }

    func fetchHydrationEvents(start: Date, end: Date) async throws -> [DrinkEvent] {
        let iso = ISO8601DateFormatter()
        let startStr = iso.string(from: start)
        let endStr   = iso.string(from: end)

        var components = URLComponents(url: baseURL.appendingPathComponent("/hydration_events"),
                                       resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "start", value: startStr),
            URLQueryItem(name: "end",   value: endStr)
        ]
        guard let url = components.url else { throw APIError.notAuthenticated }

        let apiEvents: [APIHydrationEvent] = try await performRequest(url: url)
        let iso8601 = ISO8601DateFormatter()

        return apiEvents.compactMap { event in
            guard let date = iso8601.date(from: event.timestamp) else { return nil }
            return DrinkEvent(id: event.id, timestamp: date, amountOz: event.amount, source: .api)
        }
    }

    func fetchCurrentGoal() async throws -> UserGoal {
        let apiGoal: APIGoal = try await get(path: "/goals/current")
        return UserGoal(goalOz: apiGoal.dailyGoalOz, source: .api)
    }

    // MARK: - Generic Request Helpers

    private func get<T: Decodable>(path: String) async throws -> T {
        let url = baseURL.appendingPathComponent(path)
        return try await performRequest(url: url)
    }

    private func performRequest<T: Decodable>(url: URL, method: String = "GET") async throws -> T {
        try await ensureValidToken()
        guard let token = accessToken else { throw APIError.notAuthenticated }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw APIError.invalidResponse(0)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.invalidResponse(http.statusCode)
        }

        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decodingFailed(error.localizedDescription)
        }
    }

    // MARK: - Token Management

    private func exchangeCodeForToken(code: String) async throws {
        guard let verifier = codeVerifier else { throw APIError.tokenRefreshFailed }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "grant_type":    "authorization_code",
            "code":          code,
            "redirect_uri":  redirectURI,
            "client_id":     clientID,
            "code_verifier": verifier
        ].map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw APIError.tokenRefreshFailed
        }

        let tokenResponse = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        applyTokenResponse(tokenResponse)
        isAuthenticated = true
    }

    private func refreshAccessToken() async throws {
        guard let refresh = refreshToken else { throw APIError.tokenRefreshFailed }

        var request = URLRequest(url: tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        let body = [
            "grant_type":    "refresh_token",
            "refresh_token": refresh,
            "client_id":     clientID
        ].map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        request.httpBody = body.data(using: .utf8)

        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw APIError.networkError(error)
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            logout()
            throw APIError.tokenRefreshFailed
        }

        let tokenResponse = try JSONDecoder().decode(OAuthTokenResponse.self, from: data)
        applyTokenResponse(tokenResponse)
    }

    private func ensureValidToken() async throws {
        guard isAuthenticated else { throw APIError.notAuthenticated }
        if let expiry = tokenExpiry, expiry < Date().addingTimeInterval(60) {
            try await refreshAccessToken()
        }
    }

    private func applyTokenResponse(_ response: OAuthTokenResponse) {
        accessToken  = response.accessToken
        refreshToken = response.refreshToken
        tokenExpiry  = Date().addingTimeInterval(TimeInterval(response.expiresIn))
        keychainSave(key: KeychainKey.accessToken,  value: response.accessToken)
        keychainSave(key: KeychainKey.refreshToken, value: response.refreshToken)
        keychainSave(key: KeychainKey.expiry,       value: String(tokenExpiry!.timeIntervalSince1970))
        lastSyncDate = Date()
    }

    private func loadTokensFromKeychain() {
        accessToken  = keychainLoad(key: KeychainKey.accessToken)
        refreshToken = keychainLoad(key: KeychainKey.refreshToken)
        if let expiryStr = keychainLoad(key: KeychainKey.expiry),
           let expiryTS = Double(expiryStr) {
            tokenExpiry = Date(timeIntervalSince1970: expiryTS)
        }
        isAuthenticated = accessToken != nil
    }

    // MARK: - PKCE Helpers

    private func generateCodeVerifier() -> String {
        var buffer = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, buffer.count, &buffer)
        return Data(buffer).base64URLEncoded()
    }

    private func generateCodeChallenge(from verifier: String) -> String {
        let data = Data(verifier.utf8)
        var hash = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        data.withUnsafeBytes { ptr in
            _ = CC_SHA256(ptr.baseAddress, CC_LONG(data.count), &hash)
        }
        return Data(hash).base64URLEncoded()
    }
}

// MARK: - Data Extensions

private extension Data {
    func base64URLEncoded() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - Presentation Anchor Provider

private final class PresentationAnchorProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    let anchor: ASPresentationAnchor
    init(anchor: ASPresentationAnchor) { self.anchor = anchor }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor { anchor }
}

