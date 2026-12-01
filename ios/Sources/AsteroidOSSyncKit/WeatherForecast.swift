// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import Security

public struct AsteroidWeatherPayload {
    public let city: Data
    public let conditionIDs: Data
    public let minimumTemperatures: Data
    public let maximumTemperatures: Data
}

public enum WeatherForecastError: LocalizedError {
    case invalidResponse
    case noForecast
    case invalidCoordinates

    public var errorDescription: String? {
        switch self {
        case .invalidResponse: "The weather service returned an unreadable response."
        case .noForecast: "The weather service did not return a five-day forecast."
        case .invalidCoordinates: "Enter a valid latitude and longitude."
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

    public static func save(_ value: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        guard !value.isEmpty else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let data = Data(value.utf8)
        let update = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var insert = query
            insert[kSecValueData as String] = data
            insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(insert as CFDictionary, nil)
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
        components.queryItems = [
            URLQueryItem(name: "lat", value: String(latitude)),
            URLQueryItem(name: "lon", value: String(longitude)),
            URLQueryItem(name: "appid", value: apiKey),
            URLQueryItem(name: "units", value: "metric")
        ]
        guard let url = components.url else { throw WeatherForecastError.invalidResponse }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = root["list"] as? [[String: Any]] else {
            throw WeatherForecastError.invalidResponse
        }

        let cityName = ((root["city"] as? [String: Any])?["name"] as? String) ?? ""
        var days: [[String: Any]] = []
        var dayKey: String?
        var minTemp = Double.greatestFiniteMagnitude
        var maxTemp = -Double.greatestFiniteMagnitude
        var afternoonID: Int16 = 0
        var anyRecord = false

        func finishDay() {
            guard anyRecord else { return }
            days.append(["min": minTemp, "max": maxTemp, "id": afternoonID])
        }

        let formatter = DateFormatter()
        formatter.calendar = Calendar.autoupdatingCurrent
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        for record in records {
            guard let timestamp = record["dt"] as? TimeInterval,
                  let main = record["main"] as? [String: Any],
                  let temperature = main["temp"] as? Double else { continue }
            let date = Date(timeIntervalSince1970: timestamp)
            let key = formatter.string(from: date)
            if let currentKey = dayKey, currentKey != key {
                finishDay()
                if days.count == 5 { break }
                minTemp = .greatestFiniteMagnitude
                maxTemp = -.greatestFiniteMagnitude
                afternoonID = 0
                anyRecord = false
            }
            dayKey = key
            anyRecord = true
            minTemp = min(minTemp, temperature)
            maxTemp = max(maxTemp, temperature)

            let hour = Calendar.autoupdatingCurrent.component(.hour, from: date)
            if hour >= 12, afternoonID == 0,
               let weather = record["weather"] as? [[String: Any]],
               let id = weather.first?["id"] as? Int {
                afternoonID = Int16(clamping: id)
            }
        }
        if days.count < 5 { finishDay() }
        guard days.count == 5 else { throw WeatherForecastError.noForecast }

        var ids = Data()
        var minima = Data()
        var maxima = Data()
        for day in days {
            appendInt16(day["id"] as? Int16 ?? 0, to: &ids)
            appendInt16(Int16(clamping: Int((day["min"] as? Double ?? 0).rounded())), to: &minima)
            appendInt16(Int16(clamping: Int((day["max"] as? Double ?? 0).rounded())), to: &maxima)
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

