// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Security

public struct AsteroidWeatherPayload: Equatable {
    public let city: Data
    public let conditionIDs: Data
    public let minimumTemperatures: Data
    public let maximumTemperatures: Data
}

public enum WeatherForecastError: LocalizedError, Equatable {
    case invalidResponse
    case noForecast
    case invalidCoordinates
    case invalidAPIKey
    case rateLimited
    case serviceUnavailable(Int)
    case networkUnavailable
    case keychainFailure(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "The weather service returned an unreadable response."
        case .noForecast: "The weather service did not return a five-day forecast."
        case .invalidCoordinates: "Enter a valid latitude and longitude."
        case .invalidAPIKey: "OpenWeather rejected the API key. Check it in Weather settings."
        case .rateLimited: "OpenWeather rate-limited the request. Try again later."
        case .serviceUnavailable(let status): "The weather service returned HTTP \(status). Try again later."
        case .networkUnavailable: "Could not reach the weather service. Check your connection."
        case .keychainFailure: "Could not save the API key in the Keychain."
        }
    }
}

public enum WeatherAPIKeyStore {
    private static let service = "org.asteroidos.sync.ios.weather"
    private static let account = "openweather-api-key"

    public static func load() -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Throws on Keychain failure instead of silently losing the key.
    public static func save(_ value: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        guard !value.isEmpty else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw WeatherForecastError.keychainFailure(status)
            }
            return
        }
        let data = Data(value.utf8)
        let update: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(insert as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw WeatherForecastError.keychainFailure(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw WeatherForecastError.keychainFailure(updateStatus)
        }
    }
}

/// Fetches OpenWeather's five-day forecast and encodes the same five daily
/// condition IDs and integer temperatures sent by the Android app.
public enum WeatherForecast {
    public static func fetch(latitude: Double, longitude: Double, apiKey: String) async throws -> AsteroidWeatherPayload {
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw WeatherForecastError.invalidCoordinates
        }
        var components = URLComponents(string: "https://api.openweathermap.org/data/2.5/forecast")!
        // Two decimals (~1 km) is plenty for a watch forecast and avoids
        // sending a precise location fix to the provider.
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(format: "%.2f", latitude)),
            URLQueryItem(name: "lon", value: String(format: "%.2f", longitude)),
            URLQueryItem(name: "appid", value: apiKey),
            URLQueryItem(name: "units", value: "metric")
        ]
        guard let url = components.url else { throw WeatherForecastError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            // Never surface the raw error: it can embed the request URL,
            // including the API key.
            throw WeatherForecastError.networkUnavailable
        }
        guard let http = response as? HTTPURLResponse else {
            throw WeatherForecastError.invalidResponse
        }
        switch http.statusCode {
        case 200..<300:
            break
        case 401, 403:
            throw WeatherForecastError.invalidAPIKey
        case 429:
            throw WeatherForecastError.rateLimited
        default:
            throw WeatherForecastError.serviceUnavailable(http.statusCode)
        }
        return try parse(data)
    }

    /// Pure OpenWeather JSON -> watch payload conversion, split out of the
    /// network fetch so it is unit-testable. Days are grouped in the forecast
    /// city's timezone (the response's `city.timezone` offset), not the
    /// phone's, so manual coordinates elsewhere still produce correct days.
    public static func parse(_ data: Data) throws -> AsteroidWeatherPayload {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = root["list"] as? [[String: Any]] else {
            throw WeatherForecastError.invalidResponse
        }
        let city = root["city"] as? [String: Any]
        let cityName = city?["name"] as? String ?? ""
        let timezoneOffset = (city?["timezone"] as? NSNumber)?.intValue ?? 0
        let timeZone = TimeZone(secondsFromGMT: timezoneOffset) ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        struct Day {
            var minTemp = Double.greatestFiniteMagnitude
            var maxTemp = -Double.greatestFiniteMagnitude
            var afternoonID: Int16 = 0
            var lastID: Int16 = 0
        }
        var days: [Day] = []
        var currentKey: DateComponents?
        var current = Day()
        var hasCurrent = false

        for record in records {
            guard let timestamp = (record["dt"] as? NSNumber)?.doubleValue,
                  let main = record["main"] as? [String: Any],
                  let temperature = (main["temp"] as? NSNumber)?.doubleValue else { continue }
            let date = Date(timeIntervalSince1970: timestamp)
            let key = calendar.dateComponents([.year, .month, .day], from: date)
            if let existing = currentKey, existing != key {
                if hasCurrent { days.append(current) }
                if days.count == 5 { break }
                current = Day()
                hasCurrent = false
            }
            currentKey = key
            hasCurrent = true
            current.minTemp = min(current.minTemp, temperature)
            current.maxTemp = max(current.maxTemp, temperature)
            if let weather = record["weather"] as? [[String: Any]],
               let id = (weather.first?["id"] as? NSNumber)?.intValue {
                current.lastID = Int16(clamping: id)
                let hour = calendar.component(.hour, from: date)
                if hour >= 12, current.afternoonID == 0 {
                    current.afternoonID = Int16(clamping: id)
                }
            }
        }
        if days.count < 5, hasCurrent {
            days.append(current)
        }
        guard days.count == 5 else { throw WeatherForecastError.noForecast }

        var ids = Data()
        var minima = Data()
        var maxima = Data()
        for day in days {
            // A day with no afternoon record (e.g. today, late evening)
            // falls back to its last known condition instead of blank 0.
            appendInt16(day.afternoonID != 0 ? day.afternoonID : day.lastID, to: &ids)
            appendInt16(Int16(clamping: Int(day.minTemp.rounded())), to: &minima)
            appendInt16(Int16(clamping: Int(day.maxTemp.rounded())), to: &maxima)
        }
        return AsteroidWeatherPayload(city: Data(cityName.utf8), conditionIDs: ids,
                                      minimumTemperatures: minima, maximumTemperatures: maxima)
    }

    private static func appendInt16(_ value: Int16, to data: inout Data) {
        let bits = UInt16(bitPattern: value)
        data.append(UInt8((bits >> 8) & 0xff))
        data.append(UInt8(bits & 0xff))
    }
}
