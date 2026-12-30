import Foundation

extension AmeliaModel {
    func updateGeo() async {
        guard mode == .proxy, !updatingGeo, !speedBusy, let location = selected ?? locations.first else { return }
        let revision = speedRevision
        updatingGeo = true
        defer { updatingGeo = false }
        let manager = FileManager.default
        for host in Contract.mirrors {
            let folder = LocalStorage.directory.appendingPathComponent("geo-" + UUID().uuidString)
            do {
                try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
                for name in ["geoip.dat", "geosite.dat"] {
                    let url = Contract.url(host, "/geo/" + name)
                    let (data, response) = try await AmeliaService.request(url, timeout: 20, maxBytes: 64 * 1024 * 1024)
                    let length = response.expectedContentLength
                    guard response.statusCode == 200, response.url == url, data.count > 1024,
                          length < 0 || length == Int64(data.count) else { throw AmeliaError.request }
                    try LocalStorage.write(data, to: folder.appendingPathComponent(name))
                }
                // Xray must load both RU and CATEGORY-RU before the active pair can change.
                try await CoreCheck.validate(location, routes: nil, settings: RoutingSettings(mode: .russianDirect), assets: folder)
                guard revision == speedRevision, mode == .proxy, !Task.isCancelled else {
                    try? manager.removeItem(at: folder)
                    return
                }
                let old = defaults?.string(forKey: "geoActive")
                defaults?.set(old, forKey: "geoPrevious")
                defaults?.set(folder.lastPathComponent, forKey: "geoActive")
                geoDate = Date()
                defaults?.set(geoDate, forKey: "geoDate")
                notice = "Геобазы проверены. Изменения вступят в силу при следующем подключении."
                return
            } catch {
                try? manager.removeItem(at: folder)
                if revision != speedRevision || Task.isCancelled { return }
            }
        }
        notice = "Не удалось проверить новые геобазы. Сохранены прежние."
    }

    func restoreGeo() {
        guard !updatingGeo else { return }
        defaults?.set(defaults?.string(forKey: "geoPrevious"), forKey: "geoActive")
        defaults?.removeObject(forKey: "geoPrevious")
        defaults?.removeObject(forKey: "geoDate")
        geoDate = nil
        notice = "Предыдущие геобазы выбраны для следующего подключения."
    }
}
