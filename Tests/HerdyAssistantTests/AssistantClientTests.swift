import XCTest
@testable import HerdyCore

final class AssistantClientTests: XCTestCase {
    func testFlowchartSymbolsPreserveDeclaredKindsAndInferLegacyBranches() throws {
        let result = try AssistantFlowchart.decodeResponse(#"""
        {"diagram":{"title":"Checkout","nodes":[
          {"id":"check","label":"Payment approved?","kind":"decision"},
          {"id":"legacy","label":"Manual review"},
          {"id":"dispatch","label":"Parallel dispatch","kind":"process"},
          {"id":"entry","label":"Start checkout","kind":"terminator"},
          {"id":"input","label":"Payment details","kind":"input_output"},
          {"id":"service","label":"Authorize payment","kind":"subprocess"},
          {"id":"receipt","label":"Receipt","kind":"document"},
          {"id":"store","label":"Orders database","kind":"database"},
          {"id":"connector","label":"A","kind":"connector"},
          {"id":"end","label":"Done"}
        ],"edges":[
          {"from":"check","to":"legacy","label":"Review"},
          {"from":"legacy","to":"dispatch","label":"Approved"},
          {"from":"legacy","to":"end","label":"Rejected"},
          {"from":"dispatch","to":"check"},
          {"from":"dispatch","to":"end"}
        ]}}
        """#)
        guard case .diagram(let diagram) = result else { return XCTFail("Expected a flowchart") }
        XCTAssertEqual(diagram.resolvedNodeKinds, [
            "check": .decision, "legacy": .decision, "dispatch": .process,
            "entry": .terminator, "input": .inputOutput, "service": .subprocess,
            "receipt": .document, "store": .database, "connector": .connector, "end": .terminator
        ])
    }

    func testEndpointPreservesGatewayPrefixAndRequiresTLSOffLoopback() throws {
        for address in ["http://localhost:1234/v1", "http://127.0.0.1:1234/v1", "http://[::1]:1234/v1"] {
            XCTAssertTrue(try AssistantEndpoint(address).isLoopback)
        }
        for address in [
            "http://192.168.1.10/v1", "http://localhost.example/v1", "http://localhost@other.test/v1",
            "https://key@other.test/v1", "https://other.test/v1?key=value", "file:///tmp/a", "//localhost/v1"
        ] {
            XCTAssertThrowsError(try AssistantEndpoint(address), address)
        }
        let endpoint = try AssistantEndpoint(" HTTPS://Example.Test:443/gateway/v1/ ")
        XCTAssertEqual(endpoint.requestURL(for: .openAI).absoluteString, "https://example.test/gateway/v1/chat/completions")
        XCTAssertEqual(endpoint.requestURL(for: .anthropic).absoluteString, "https://example.test/gateway/v1/messages")
    }

    func testProviderAuthAndFollowUpPayloads() throws {
        for provider in AssistantProvider.allCases {
            var profile = AssistantProfile(provider: provider)
            profile.model = "dev-model"
            profile.streaming = false
            XCTAssertThrowsError(try AssistantClient(provider: provider, profile: profile, apiKey: nil))
            let client = try AssistantClient(provider: provider, profile: profile, apiKey: "fake-test-key")
            let messages: [AssistantMessage] = [.user("Check this site")]
            let initial = try client.request(messages: messages, allowActions: false)
            XCTAssertNil(try payload(initial)["tools"])
            XCTAssertEqual(try payload(initial)["stream"] as? Bool, false)
            XCTAssertFalse(String(decoding: try XCTUnwrap(initial.httpBody), as: UTF8.self).contains("fake-test-key"))
            let reply = AssistantReply(text: "Checking", proposal: AssistantProposal(action: .refreshHealth, id: "test-id"))
            let followUp = try client.request(messages: messages, allowActions: false, exchange: (reply, "Healthy", false))
            let body = try payload(followUp)
            let result = try XCTUnwrap((body["messages"] as? [[String: Any]])?.last)
            switch provider {
            case .openAI:
                XCTAssertEqual(initial.value(forHTTPHeaderField: "Authorization"), "Bearer fake-test-key")
                XCTAssertNil(initial.value(forHTTPHeaderField: "x-api-key"))
                XCTAssertEqual(body["tool_choice"] as? String, "none")
                XCTAssertEqual(result["tool_call_id"] as? String, "test-id")
                XCTAssertEqual(result["content"] as? String, "Healthy")
            case .anthropic:
                XCTAssertNil(initial.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(initial.value(forHTTPHeaderField: "x-api-key"), "fake-test-key")
                XCTAssertEqual(initial.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
                XCTAssertEqual((body["tool_choice"] as? [String: String])?["type"], "none")
                let block = try XCTUnwrap((result["content"] as? [[String: Any]])?.first)
                XCTAssertEqual(block["tool_use_id"] as? String, "test-id")
                XCTAssertEqual(block["content"] as? String, "Healthy")
            }
        }
    }

    func testOpenAIAssemblesSplitToolInputAndRejectsExtraArgumentsOrCalls() throws {
        let frames = [
            #"{"choices":[{"delta":{"content":"One check. ","tool_calls":[{"index":0,"id":"test-id","type":"function","function":{"name":"propose_site_action","arguments":"{\"act"}}]}}]}"#,
            #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"ion\":\"refresh_health\"}"}}]},"finish_reason":"tool_calls"}]}"#
        ]
        var decoder = AssistantResponseDecoder(provider: .openAI)
        for frame in frames { _ = try decoder.consumeEvent(frame) }
        _ = try decoder.consumeEvent("[DONE]")
        XCTAssertEqual(try decoder.reply(allowsProposal: true).text, "One check. ")
        XCTAssertEqual(try decoder.reply(allowsProposal: true).proposal?.action, .refreshHealth)
        XCTAssertThrowsError(try decoder.reply(allowsProposal: false))

        let extra = #"{"choices":[{"message":{"tool_calls":[{"id":"test-id","type":"function","function":{"name":"propose_site_action","arguments":"{\"action\":\"restart\",\"site\":\"other\"}"}}]},"finish_reason":"tool_calls"}]}"#
        var invalid = AssistantResponseDecoder(provider: .openAI)
        try invalid.consumeJSON(Data(extra.utf8))
        XCTAssertThrowsError(try invalid.reply(allowsProposal: true))

        let multiple = #"{"choices":[{"message":{"tool_calls":[{"id":"one","function":{"name":"propose_site_action","arguments":"{\"action\":\"start\"}"}},{"id":"two","function":{"name":"propose_site_action","arguments":"{\"action\":\"stop\"}"}}]},"finish_reason":"tool_calls"}]}"#
        var repeated = AssistantResponseDecoder(provider: .openAI)
        try repeated.consumeJSON(Data(multiple.utf8))
        XCTAssertThrowsError(try repeated.reply(allowsProposal: true))
    }

    func testAnthropicDiagnosticCallIsScopedAndReturnsToolResult() throws {
        let response = #"{"content":[{"type":"tool_use","id":"diagnostic","name":"diagnose_site","input":{"site_id":"demo"}}],"stop_reason":"tool_use"}"#
        var decoder = AssistantResponseDecoder(provider: .anthropic)
        try decoder.consumeJSON(Data(response.utf8))
        XCTAssertThrowsError(try decoder.reply(allowsProposal: true))
        let reply = try decoder.reply(allowsProposal: false, allowsSiteReads: true)
        XCTAssertEqual(reply.readCall?.siteID, "demo")
        XCTAssertNil(reply.proposal)

        var profile = AssistantProfile(provider: .anthropic)
        profile.model = "test"
        let client = try AssistantClient(provider: .anthropic, profile: profile, apiKey: "test")
        let followUp = try client.request(messages: [.user("Diagnose demo")], allowActions: false,
                                          exchange: (reply, "Unhealthy", false))
        let body = try payload(followUp)
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        let result = try XCTUnwrap((messages.last?["content"] as? [[String: Any]])?.first)
        XCTAssertEqual(result["tool_use_id"] as? String, "diagnostic")
        XCTAssertEqual(result["content"] as? String, "Unhealthy")
    }

    func testAnthropicRequiresCompleteStreamBeforeProposingAction() throws {
        let input = """
        : keep-alive\r
        event: content_block_start\r
        data: {"type":"content_block_start","index":2,\r
        data: "content_block":{"type":"tool_use","id":"t1","name":"propose_site_action","input":{}}}\r
        \r
        data: {"type":"content_block_delta","index":2,"delta":{"type":"input_json_delta","partial_json":"{\\"action\\":\\"restart\\"}"}}\r
        \r
        data: {"type":"message_delta","delta":{"stop_reason":"tool_use"}}\r
        \r

        """
        var parser = AssistantEventStream()
        var decoder = AssistantResponseDecoder(provider: .anthropic)
        for byte in input.utf8 {
            if let event = parser.append(byte) { _ = try decoder.consumeEvent(event) }
        }
        XCTAssertThrowsError(try decoder.reply(allowsProposal: true))
        _ = try decoder.consumeEvent(#"{"type":"message_stop"}"#)
        XCTAssertEqual(try decoder.reply(allowsProposal: true).proposal?.action, .restart)
    }

    func testLoopbackHTTPAcceptsSSEAndJSONAndRejectsRedirectsAndProviderErrors() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }

        for provider in AssistantProvider.allCases {
            var profile = AssistantProfile(provider: provider)
            profile.baseURL = server.baseURL + "/stream/v1"
            profile.model = "mock"
            let client = try AssistantClient(provider: provider, profile: profile, apiKey: nil)
            var deltas: [String] = []
            let reply = try await client.reply(messages: [.user("hello")], allowActions: false) { deltas.append($0) }
            XCTAssertEqual(deltas, ["Hel", "lo"])
            XCTAssertEqual(reply.text, "Hello")

            profile.streaming = false
            profile.baseURL = server.baseURL + "/json/v1"
            let plainClient = try AssistantClient(provider: provider, profile: profile, apiKey: nil)
            let plain = try await plainClient.reply(messages: [.user("hello")], allowActions: false) { _ in }
            XCTAssertEqual(plain.text, "JSON reply")
        }

        var profile = AssistantProfile(provider: .openAI)
        profile.model = "mock"
        let outcomes: [(String, AssistantError)] = [
            ("auth", .httpStatus(401)), ("quota", .httpStatus(429)), ("reject", .incompatible),
            ("redirect", .httpStatus(302)), ("malformed", .invalidResponse)
        ]
        for (route, error) in outcomes {
            profile.baseURL = server.baseURL + "/" + route
            let client = try AssistantClient(provider: .openAI, profile: profile, apiKey: nil)
            do {
                _ = try await client.reply(messages: [.user("hello")], allowActions: true) { _ in }
                XCTFail("Expected \(error) from \(route)")
            } catch let observed as AssistantError {
                XCTAssertEqual(observed, error)
            }
        }
    }

    func testQuickConfigUsesOnlySummaryAndNoTools() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = root.appendingPathComponent("package.json")
        try #"{"scripts":{"dev:api":"echo SENTINEL"}}"#.write(to: manifest, atomically: true, encoding: .utf8)
        try "TOKEN=SENTINEL".write(to: root.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        let scan = ProjectScanner.scan(root.path)
        XCTAssertTrue(scan.needsAI)
        for provider in AssistantProvider.allCases {
            var profile = AssistantProfile(provider: provider)
            profile.baseURL = server.baseURL + "/quick-config"
            profile.model = "test"
            profile.streaming = false
            let client = try AssistantClient(provider: provider, profile: profile, apiKey: nil)
            let result = try await client.suggestQuickConfig(scan)
            XCTAssertEqual(result.command, "npm run dev:api")
            XCTAssertNil(CommandValidator.issue(command: result.command, port: result.port, path: root.path))
        }
        try "".write(to: root.appendingPathComponent("bun.lock"), atomically: true, encoding: .utf8)
        try #"{"scripts":{"dev:api":"bun server.ts"}}"#.write(to: manifest, atomically: true, encoding: .utf8)
        try "app.listen(3000) // SENTINEL".write(to: root.appendingPathComponent("server.ts"), atomically: true, encoding: .utf8)
        var bunProfile = AssistantProfile(provider: .openAI)
        bunProfile.baseURL = server.baseURL + "/quick-config"
        bunProfile.model = "test"
        bunProfile.streaming = false
        let client = try AssistantClient(provider: .openAI, profile: bunProfile, apiKey: nil)
        let corrected = try await client.suggestQuickConfig(ProjectScanner.scan(root.path))
        XCTAssertEqual(corrected.command, "bun run dev:api")
        XCTAssertEqual(corrected.port, 3000)
        try "{}".write(to: manifest, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(ProjectScanner.scan(root.path), scan)
        XCTAssertNotNil(CommandValidator.issue(command: "npm run dev:api", port: 8080, path: root.path))
    }

    func testCancellingAnActiveStream() async throws {
        let server = try AssistantMockServer()
        defer { server.stop() }
        var profile = AssistantProfile(provider: .openAI)
        profile.baseURL = server.baseURL + "/slow"
        profile.model = "mock"
        let client = try AssistantClient(provider: .openAI, profile: profile, apiKey: nil)
        let started = expectation(description: "Received first event")
        let task = Task {
            try await client.reply(messages: [.user("hello")], allowActions: true) { _ in started.fulfill() }
        }
        defer { task.cancel() }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation returned a successful completion")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
    }

    func testLogExcerptKeepsRecentSiteLinesWithinBothLimits() {
        let entries = [
            LogEntry(source: "A", stream: .stderr, message: (1...45).map { "line \($0)" }.joined(separator: "\n")),
            LogEntry(source: "B", message: "other site's log")
        ]
        let excerpt = AssistantLogExcerpt.make(from: entries, siteID: "A")
        XCTAssertTrue(AssistantLogExcerpt.fits(excerpt))
        XCTAssertEqual(excerpt.split(separator: "\n").count, 40)
        XCTAssertTrue(excerpt.hasPrefix("[stderr] line 6\n"))
        XCTAssertTrue(excerpt.hasSuffix("[stderr] line 45"))
        XCTAssertFalse(excerpt.contains("other site"))
        let wide = AssistantLogExcerpt.make(from: [LogEntry(source: "A", message: String(repeating: "🐾", count: 3000))], siteID: "A")
        XCTAssertTrue(AssistantLogExcerpt.fits(wide))
        XCTAssertFalse(wide.contains("�"))
    }

    private func payload(_ request: URLRequest) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
    }
}

final class AssistantMockServer {
    private let process = Process()
    let baseURL: String

    init() throws {
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ruby")
        process.arguments = ["-rsocket", "-rjson", "-e", #"""
        server = TCPServer.new('127.0.0.1', 0)
        STDOUT.syswrite(server.addr[1].to_s)
        loop do
          client = server.accept
          begin
            path = client.gets.split[1]
            headers = {}
            while (line = client.gets) && line != "\r\n"
              key, value = line.split(':', 2)
              headers[key.downcase] = value.strip
            end
            request = JSON.parse(client.read(headers.fetch('content-length').to_i))
            route = path.split('/')[1]
            openai = path.end_with?('/chat/completions')
            if route == 'stream' || route == 'slow'
              client.write("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
              ['Hel', 'lo'].each do |part|
                object = openai ? {choices: [{delta: {content: part}}]} : {type: 'content_block_delta', delta: {type: 'text_delta', text: part}}
                client.write('data: ' + JSON.generate(object) + "\n\n")
                sleep 30 if route == 'slow'
              end
              event = openai ? '[DONE]' : JSON.generate(type: 'message_stop')
              client.write("data: #{event}\n\n")
              next
            end
            status = { 'auth' => 401, 'quota' => 429, 'reject' => 400, 'redirect' => 302 }.fetch(route, 200)
            location = route == 'redirect' ? "Location: /json/v1/chat/completions\r\n" : ""
            object = openai ? {choices: [{message: {content: 'JSON reply'}, finish_reason: 'stop'}]} : {content: [{type: 'text', text: 'JSON reply'}], stop_reason: 'end_turn'}
            if route == 'saved-credential' && headers['authorization'] != 'Bearer fixture-key'
              status = 401
            end
            if route == 'quick-config'
              serialized = JSON.generate(request)
              status = 400 if request['tools'] || serialized.include?('SENTINEL') || !serialized.include?('dev:api')
              answer = JSON.generate(command: 'npm run dev:api', port: 8080, reason: 'Matching script')
              object = openai ? {choices: [{message: {content: answer}, finish_reason: 'stop'}]} : {content: [{type: 'text', text: answer}], stop_reason: 'end_turn'}
            end
            if route == 'decision-test'
              expected_models = ['openrouter/typesafe/jev-1.14', 'cf/@cf/cloudflare/clef-flash']
              valid = path == '/decision-test/v1/systemone' && expected_models.include?(request['model']) &&
                      request['state'] == 'A red apple.' && request.keys.sort == ['model', 'questions', 'state'] &&
                      request.dig('questions', 'selection', 'type') == 'choice'
              status = 400 unless valid
              object = {answers: {selection: {choice: 'red', probabilities: {red: 0.95, blue: 0.05}}}}
            end
            if route == 'flowchart'
              if path.end_with?('/systemone')
                choice = request['state'].include?('offline') ? nil : 'create'
                status = 503 unless choice
                options = request.dig('questions', 'selection', 'criteria')
                status = 400 unless request.keys.sort == ['model', 'questions', 'state'] &&
                                    request['state'].start_with?('Gambarkan') && options.key?('create')
                probabilities = options.keys.to_h { |name| [name, name == choice ? 1 : 0] }
                object = {answers: {selection: {choice: choice, probabilities: probabilities}}}
              elsif request.fetch('messages').first['content'].include?('one directed flowchart')
                input = JSON.parse(request.fetch('messages').last['content'])
                prompt = input.fetch('request')
                previous = input['previousDiagram']
                title = previous ? "Revision of #{previous.fetch('title')}" : (prompt.include?('second') ? 'Second flowchart' : 'Checkout flowchart')
                destination = prompt.include?('invalid') ? 'missing' : 'check'
                status = 400 if request['tools'] || input.keys.sort != (previous ? ['previousDiagram', 'request'] : ['request'])
                diagram = {
                  title: title,
                  nodes: [{id: 'start', label: 'Start', kind: 'process'},
                          {id: 'check', label: 'Payment approved?', kind: 'decision', detail: 'Verify payment status'}],
                  edges: [{from: 'start', to: destination, label: 'Proceed'}, {from: 'check', to: 'start', label: 'Retry'}]
                }
                object[:choices][0][:message][:content] = JSON.generate(diagram: diagram)
              end
            end
            if route == 'connection-test'
              expected_path = request['model'] == 'draft-openAI' ? '/connection-test/chat/completions' : '/connection-test/messages'
              unless path == expected_path && ['draft-openAI', 'draft-anthropic'].include?(request['model']) &&
                     request['stream'] == false && !request['tools'] &&
                     request.fetch('messages').reject { |message| message['role'] == 'system' } == [{'role' => 'user', 'content' => 'Reply with OK.'}]
                status = 400
              end
              credential = openai ? headers['authorization'] : headers['x-api-key']
              status = 401 unless credential == (openai ? 'Bearer draft-key' : 'draft-key')
            end
            if ['actions', 'summary-error'].include?(route) && openai
              last = request.fetch('messages').last
              if last['role'] == 'tool'
                status = 400 unless request['tool_choice'] == 'none'
                status = 503 if route == 'summary-error'
                object[:choices][0][:message][:content] = "Observed: #{last['content']}"
              elsif request['tools'] && (action = JSON.parse(last['content'])['user_message'][/\Apropose (\w+)\z/, 1])
                call = {id: 'mock-call', type: 'function', function: {name: 'propose_site_action', arguments: JSON.generate(action: action)}}
                object = {choices: [{message: {content: nil, tool_calls: [call]}, finish_reason: 'tool_calls'}]}
              end
            end
            if route == 'privacy' && openai
              messages = request.fetch('messages')
              current = JSON.parse(messages.last['content'])
              if current['site_process_logs']
                object[:choices][0][:message][:content] = current['site_process_logs']
              elsif JSON.generate(messages).include?('SENTINEL')
                status = 400
              end
            end
            if ['diagnosis', 'varlock'].include?(route) && openai
              last = request.fetch('messages').last
              if last['role'] == 'tool'
                result = JSON.parse(last['content'])
                if route == 'varlock'
                  expected = {'source'=>'validation','status'=>'invalid','issues'=>[{'name'=>'DEMO_PORT','reason'=>'number'}]}
                  status = 400 unless result['varlock'] == expected && !JSON.generate(request).include?('SENTINEL')
                else
                  status = 400 unless last['tool_call_id'] == 'diagnosis-call' && request['tool_choice'] == 'none' &&
                                    result['process'] == 'unmanaged' && result['health'] == 'unavailable'
                end
                object[:choices][0][:message][:content] = result['health_detail']
              else
                context = JSON.parse(last['content'])['site_context']
                names = request.fetch('tools').map { |tool| tool.fetch('function').fetch('name') }
                status = 400 unless context == "Site ID: demo\nDomain: demo.test" &&
                                    names == ['list_sites', 'diagnose_site', 'propose_site_action']
                call = {id: 'diagnosis-call', type: 'function', function: {name: 'diagnose_site', arguments: JSON.generate(site_id: 'demo')}}
                object = {choices: [{message: {content: nil, tool_calls: [call]}, finish_reason: 'tool_calls'}]}
              end
            end
            if route == 'feature'
              input = JSON.parse(request.fetch('messages').last.fetch('content'))
              status = 400 unless !request['tools'] && input['evidence'].any? { |entry| entry['code'].include?('function checkout()') }
              status = 503 if request['model'] == 'unavailable'
              nodes = [
                {id: 'checkout', title: {en: 'Checkout', id: 'Pembayaran'}, summary: {en: 'Place order', id: 'Buat pesanan'}, inferred: false, references: ['e1']},
                {id: 'notify', title: {en: 'Notify', id: 'Beri tahu'}, summary: {en: 'May send a receipt', id: 'Mungkin mengirim kuitansi'}, inferred: true, references: []}
              ]
              nodes.first[:kind] = 'decision' if input.fetch('level') > 0
              graph = JSON.generate(
                title: {en: 'Example feature flow', id: 'Contoh alur fitur'}, limitation: {en: '', id: ''},
                nodes: nodes,
                edges: [{from: 'checkout', to: 'notify', label: {en: 'Success', id: 'Berhasil'}, inferred: true, references: []}]
              )
              object = openai ? {choices: [{message: {content: graph}, finish_reason: 'stop'}]} : {content: [{type: 'text', text: graph}], stop_reason: 'end_turn'}
            end
            body = route == 'malformed' ? "{" : JSON.generate(object)
            client.write("HTTP/1.1 #{status} Response\r\n#{location}Content-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
          rescue EOFError, IOError, SystemCallError
          ensure
            client.close
          end
        end
        """#]
        process.standardOutput = output
        try process.run()
        let portData = output.fileHandleForReading.availableData
        guard let port = Int(String(decoding: portData, as: UTF8.self)) else {
            process.terminate()
            throw URLError(.cannotConnectToHost)
        }
        baseURL = "http://127.0.0.1:\(port)"
    }

    func stop() {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }
}
