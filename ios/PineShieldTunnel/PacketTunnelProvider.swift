import Foundation
import NetworkExtension
import os

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
    private let logger = Logger(subsystem: SharedConfig.tunnelBundleID, category: "PacketTunnel")
    private let store = SharedStore.shared

    // Use IP literals so upstream DoH requests never trigger DNS recursion back into the tunnel.
    private let upstreamEndpoints: [URL] = [
        URL(string: "https://1.1.1.1/dns-query")!,
        URL(string: "https://1.0.0.1/dns-query")!
    ]

    private lazy var dohSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    override func startTunnel(
        options: [String: NSObject]?,
        completionHandler: @escaping (Error?) -> Void
    ) {
        let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "198.18.0.1")

        // Split-DNS tunnel: route only our virtual DNS resolver IP through the tunnel,
        // leaving video streams and general traffic on the native interface path.
        let ipv4Settings = NEIPv4Settings(
            addresses: ["198.18.0.2"],
            subnetMasks: ["255.255.255.0"]
        )
        ipv4Settings.includedRoutes = [
            NEIPv4Route(destinationAddress: "198.18.0.1", subnetMask: "255.255.255.255")
        ]
        settings.ipv4Settings = ipv4Settings

        let dnsSettings = NEDNSSettings(servers: ["198.18.0.1"])
        dnsSettings.matchDomains = [""]
        dnsSettings.matchDomainsNoSearch = true
        settings.dnsSettings = dnsSettings

        setTunnelNetworkSettings(settings) { [weak self] error in
            if let error {
                self?.logger.error("Failed to apply tunnel settings: \(error.localizedDescription)")
                completionHandler(error)
                return
            }
            self?.logger.info("PineShield split-DNS tunnel started.")
            self?.readPacketsLoop()
            completionHandler(nil)
        }
    }

    override func stopTunnel(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        dohSession.invalidateAndCancel()
        logger.info("PineShield tunnel stopped (reason: \(reason.rawValue)).")
        completionHandler()
    }

    private func readPacketsLoop() {
        packetFlow.readPackets { [weak self] packets, protocols in
            guard let self else { return }
            for (index, packet) in packets.enumerated() {
                let proto = protocols[index]
                self.handlePacket(packet, protocolNumber: proto)
            }
            self.readPacketsLoop()
        }
    }

    private func handlePacket(_ packet: Data, protocolNumber: NSNumber) {
        guard protocolNumber.int32Value == AF_INET else { return }
        guard let request = DNSWireCodec.extractDNSRequest(from: packet) else { return }

        let mode = store.filterMode
        let customAllow = Set(store.customAllowlist)
        let decision = DomainMatcher.evaluate(
            domain: request.query.qname,
            mode: mode,
            customAllowlist: customAllow
        )
        store.recordQuery(
            domain: decision.domain,
            blocked: decision.blocked,
            matchedRule: decision.matchedRule
        )

        if decision.blocked {
            let blockedDNS = DNSWireCodec.buildBlockedDNSResponse(
                queryData: request.dnsPayload,
                parsed: request.query
            )
            if let replyPacket = DNSWireCodec.wrapReplyPacket(for: request, dnsResponse: blockedDNS) {
                packetFlow.writePackets([replyPacket], withProtocols: [protocolNumber])
            }
            return
        }

        forwardUpstreamDoH(request: request, protocolNumber: protocolNumber, endpointIndex: 0)
    }

    private func forwardUpstreamDoH(
        request: DNSRequestPacket,
        protocolNumber: NSNumber,
        endpointIndex: Int
    ) {
        guard endpointIndex < upstreamEndpoints.count else { return }

        var urlRequest = URLRequest(url: upstreamEndpoints[endpointIndex])
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/dns-message", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/dns-message", forHTTPHeaderField: "Accept")
        urlRequest.httpBody = request.dnsPayload

        let task = dohSession.dataTask(with: urlRequest) { [weak self] data, response, error in
            guard let self else { return }
            if let httpResp = response as? HTTPURLResponse,
               httpResp.statusCode == 200,
               let data,
               data.count >= 12,
               let replyPacket = DNSWireCodec.wrapReplyPacket(for: request, dnsResponse: data) {
                self.packetFlow.writePackets([replyPacket], withProtocols: [protocolNumber])
                return
            }

            if let error {
                self.logger.debug("Upstream DoH failed (\(endpointIndex)): \(error.localizedDescription)")
            }
            self.forwardUpstreamDoH(
                request: request,
                protocolNumber: protocolNumber,
                endpointIndex: endpointIndex + 1
            )
        }
        task.resume()
    }
}
