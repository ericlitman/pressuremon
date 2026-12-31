import AppKit
import PressuremonKit
import UserNotifications

extension AppModel {
    var isNotificationMonitoringActive: Bool {
        notificationsEnabled && notificationAuthorization != .denied
    }

    var activeMutedNotifications: [MutedNotification] {
        mutedNotifications.filter { $0.serverURL == notificationServerURL }.sorted {
            let order = displayName(forMuted: $0)
                .localizedStandardCompare(displayName(forMuted: $1))
            return order == .orderedSame
                ? $0.key.metric.sortOrder < $1.key.metric.sortOrder : order == .orderedAscending
        }
    }

    func displayName(forMuted item: MutedNotification) -> String {
        snapshot.hosts.first { $0.id == item.key.hostID }?.displayName ?? item.hostName
    }

    func isMuted(hostID: String, metric: NotificationMetric) -> Bool {
        let key = NotificationKey(hostID: hostID, metric: metric)
        return activeMutedNotifications.contains { $0.key == key }
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        guard enabled else {
            notificationsEnabled = false
            preferences.notificationsEnabled = false
            resetRedState()
            setTimer()
            return
        }
        guard !notificationsEnabled, notificationEnableTask == nil else { return }
        notificationEnableTask = Task {
            defer { notificationEnableTask = nil }
            let granted = await notificationClient.requestAuthorization()
            await refreshNotificationAuthorization()
            guard granted else { return }
            notificationsEnabled = true
            preferences.notificationsEnabled = true
            setTimer()
        }
    }

    func refreshNotificationAuthorization() async {
        let status = await notificationClient.authorizationStatus()
        guard status != notificationAuthorization else { return }
        notificationAuthorization = status
        if status == .denied {
            resetRedState()
        }
        setTimer()
    }

    func openSystemNotificationSettings() {
        NSWorkspace.shared.open(
            URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!
        )
    }

    func evaluateNotifications(for snapshot: FleetSnapshot) async {
        guard isNotificationMonitoringActive else { return }
        let prior = redStateTracker.conditions
        let evaluation = redStateTracker.evaluate(
            snapshot: snapshot,
            hiddenHostIDs: hiddenHostIDs,
            mutedKeys: Set(activeMutedNotifications.map(\.key))
        )
        persistRedState()
        if !evaluation.identifiersToClear.isEmpty {
            notificationClient.removeDelivered(identifiers: evaluation.identifiersToClear)
        }
        guard !evaluation.notificationsToSend.isEmpty else { return }
        let delivered = await notificationClient.deliver(evaluation.notificationsToSend)
        for key in evaluation.notificationsToSend.map(\.key) {
            if !delivered.contains(key) {
                redStateTracker.revertFailedDelivery(key, to: prior[key])
            } else if redStateTracker.conditions[key] != .suppressed(delivered: true) {
                notificationClient.removeDelivered(identifiers: [key.notificationIdentifier])
            }
        }
        persistRedState()
    }

    func clearPendingNotifications() {
        redStateTracker.clearPending()
        persistRedState()
    }

    func resetRedState() {
        redStateTracker = RedStateTracker(persistedConditions: nil)
        persistRedState()
        notificationClient.removeAllDelivered()
    }

    func clearNotifications(for hosts: [DiscoveredHost]) {
        let hostIDs = Set(hosts.flatMap { [$0.id, $0.nodeName] })
        for hostID in hostIDs {
            _ = redStateTracker.clearHost(hostID)
        }
        persistRedState()
        notificationClient.removeDelivered(identifiers: hostIDs.flatMap { hostID in
            NotificationMetric.allCases.map {
                NotificationKey(hostID: hostID, metric: $0).notificationIdentifier
            }
        })
    }

    func muteNotification(hostID: String, metric: NotificationMetric, hostName: String) {
        let item = MutedNotification(
            serverURL: notificationServerURL,
            key: NotificationKey(hostID: hostID, metric: metric),
            hostName: hostName
        )
        mutedNotifications = mutedNotifications.filter { $0.id != item.id } + [item]
        preferences.mutedNotifications = mutedNotifications
        _ = redStateTracker.markMuted(item.key)
        persistRedState()
        notificationClient.removeDelivered(identifiers: [item.key.notificationIdentifier])
    }

    func unmuteNotification(_ key: NotificationKey) {
        mutedNotifications.removeAll { $0.serverURL == notificationServerURL && $0.key == key }
        preferences.mutedNotifications = mutedNotifications
    }

    func expandHost(_ hostID: String) {
        guard let host = snapshot.hosts.first(where: { $0.id == hostID }),
              !isHidden(id: host.id, nodeName: host.nodeName)
        else {
            pendingExpandHostID = hostID
            return
        }
        if expandedID != hostID {
            toggleExpanded(hostID)
        }
    }

    func resolvePendingExpansion() {
        guard let hostID = pendingExpandHostID else { return }
        expandHost(hostID)
        pendingExpandHostID = nil
    }

    private var notificationServerURL: String {
        preferences.selectedParentURL?.absoluteString ?? ""
    }

    private func persistRedState() {
        preferences.redNotificationState = redStateTracker.persistedConditions
    }
}
