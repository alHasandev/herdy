import Foundation
import XCTest
@testable import HerdyCore

final class CodeGraphTests: XCTestCase {
    func testSvelteKitHandlersDisplayTheirRoute() {
        func displayName(_ name: String, _ path: String) -> String {
            CodeGraphSymbol(id: "function", name: name, path: path, kind: "Function", line: nil).displayName
        }

        XCTAssertEqual(displayName("GET", "apps/web/src/routes/(private)/employees/[id]/+server.ts"), "GET /employees/[id]")
        XCTAssertEqual(displayName("POST", "src/routes/+server.js"), "POST /")
        XCTAssertEqual(displayName("GET", "src/routes/employees/client.ts"), "GET")
        XCTAssertEqual(displayName("load", "src/routes/employees/+server.ts"), "load")
    }

    func testExportsMermaidWithTableReferencesAndRecursiveCalls() {
        let focus = CodeGraphSymbol(id: "focus", name: "save\"", path: "src/a.php", kind: "Method", line: 42)
        let neighbor = CodeGraphSymbol(id: "neighbor", name: "save", path: "src/b.php", kind: "Method", line: nil)
        let reporting = CodeGraphTable(name: "public.orders", connection: "reporting")
        let primary = CodeGraphTable(name: "public.orders", connection: nil)
        let graph = CodeCallGraph(
            focus: focus,
            callers: CodeGraphResults([neighbor, focus], limit: 2),
            callees: CodeGraphResults([neighbor, focus], limit: 2),
            tableReferences: [
                CodeGraphTableReference(symbolID: focus.id, table: reporting),
                CodeGraphTableReference(symbolID: neighbor.id, table: reporting),
                CodeGraphTableReference(symbolID: neighbor.id, table: primary)
            ]
        )

        XCTAssertEqual(graph.mermaidMarkdown(), """
        ```mermaid
        flowchart LR
            symbol_1["save · src/b.php"]
            symbol_2["save#34; · src/a.php:42"]:::focus
            classDef focus stroke-width:3px
            table_1[("public.orders · Connection: reporting")]
            table_2[("public.orders")]
            symbol_1 --> symbol_2
            symbol_2 --> symbol_2
            symbol_2 --> symbol_1
            symbol_2 -.-> table_1
            symbol_1 -.-> table_1
            symbol_1 -.-> table_2
        ```
        """ + "\n")
    }

    func testDecodesGitNexusRowsWithPipesAndOneBasedLines() throws {
        let markdown = """
        | symbol |
        | --- |
        | {"id":"Function:a","name":"render","path":"src/a | b.ts","kind":"Function","line":0} |
        | {"id":"Method:b","name":"render","path":"src/other.php","kind":"Method","line":null} |
        """
        let payload = try JSONSerialization.data(withJSONObject: ["markdown": markdown, "row_count": 2])
        let rows = try CodeGraphQuery.decodeRows(payload).map(\.symbol)

        XCTAssertEqual(rows.map(\.id), ["Function:a", "Method:b"])
        XCTAssertEqual(rows.first?.path, "src/a | b.ts")
        XCTAssertEqual(rows.first?.line, 1)
        XCTAssertNil(rows.last?.line)

        let limited = CodeGraphResults(rows, limit: 1)
        XCTAssertEqual(limited.symbols.map(\.id), ["Function:a"])
        XCTAssertTrue(limited.isTruncated)
        XCTAssertFalse(CodeGraphResults(rows, limit: 2).isTruncated)
        XCTAssertTrue(try CodeGraphQuery.decodeRows(Data("[]".utf8)).isEmpty)
        XCTAssertThrowsError(try CodeGraphQuery.decodeRows(Data(#"{"error":"database unavailable"}"#.utf8)))
        let malformed = try JSONSerialization.data(withJSONObject: ["markdown": markdown, "row_count": 3])
        XCTAssertThrowsError(try CodeGraphQuery.decodeRows(malformed))
    }

    func testSourceFileMustRemainInsideTheWorktree() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appendingPathComponent("project", isDirectory: true)
        let other = folder.appendingPathComponent("project-other/file.ts")
        try write("export {}", to: other)
        try write("export {}", to: root.appendingPathComponent("src/file.ts"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape.ts"), withDestinationURL: other)

        XCTAssertNotNil(CodeGraphIndex.sourceURL(for: "src/file.ts", in: root))
        XCTAssertNil(CodeGraphIndex.sourceURL(for: "src/missing.ts", in: root))
        XCTAssertNil(CodeGraphIndex.sourceURL(for: "src", in: root))
        XCTAssertNil(CodeGraphIndex.sourceURL(for: other.path, in: root))
        XCTAssertNil(CodeGraphIndex.sourceURL(for: "../project-other/file.ts", in: root))
        XCTAssertNil(CodeGraphIndex.sourceURL(for: "escape.ts", in: root))
    }

    func testDetectsLiteralTablesAndSkipsDynamicOrCommentedReferences() {
        let source = #"""
        // DB::table('commented_out')->get();
        /* DB::table('also_commented')->get(); */
        $example = "DB::table('documentation')->get()";
        DB::table('orders as o')->get();
        DB::table('orders')->count();
        DB::connection('reporting')->table('orders')->get();
        DB::table($dynamic)->get();
        DB::table('orders_' . $month)->get();
        DB::connection($connection)->table('unknown_connection')->get();
        DB::select("SELECT EXTRACT(YEAR FROM created_at), 'FROM not_a_table'
            FROM public.orders JOIN `customers` ON customers.id = orders.customer_id");
        DB::select("SELECT * FROM $tenant.orders");
        DB::statement('INSERT INTO audit.events (name) VALUES (?)', [$name]);
        DB::statement('UPDATE audit.events SET name = ?', [$name]);
        DB::delete('DELETE FROM audit.events WHERE name = ?', [$name]);
        """#
        let tables = CodeGraphDatabase.tables(in: source, path: "app/Queries.php")
        XCTAssertEqual(tables, [
            CodeGraphTable(name: "orders", connection: nil),
            CodeGraphTable(name: "orders", connection: "reporting"),
            CodeGraphTable(name: "public.orders", connection: nil),
            CodeGraphTable(name: "customers", connection: nil),
            CodeGraphTable(name: "audit.events", connection: nil)
        ])

        let script = #"""
        const activity = await supabase.from('activity').select('*');
        const all = await pool.query("SELECT * FROM \"reporting\".\"daily\" WHERE day = $1", [day]);
        const dynamic = await pool.query(`SELECT * FROM ${schema}.daily`);
        """#
        XCTAssertEqual(CodeGraphDatabase.tables(in: script, path: "queries.ts").map(\.name), ["activity", "reporting.daily"])
    }

    func testResolvesEloquentTablesFromIndexedPHPMethod() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        try write(#"{"autoload":{"psr-4":{"App\\":["src/","app/"]}}}"#, to: root.appendingPathComponent("composer.json"))
        try write(#"""
        <?php
        namespace App\Models;
        use Illuminate\Database\Eloquent\Model;
        class RbActionPlan extends Model {}
        """#, to: root.appendingPathComponent("app/Models/RbActionPlan.php"))
        try write(#"""
        <?php
        namespace App\Models;
        class ArchivedReport extends \Illuminate\Database\Eloquent\Model {
            protected $table = 'history.archived_reports';
            protected $connection = 'reporting';
        }
        """#, to: root.appendingPathComponent("app/Models/ArchivedReport.php"))
        try write(#"""
        <?php
        namespace App\Services;
        class ReportService {}
        """#, to: root.appendingPathComponent("app/Services/ReportService.php"))

        let path = "tests/Feature/AnalyzeActionPlanTest.php"
        let header = #"""
        <?php
        namespace Tests\Feature;
        use App\Models\RbActionPlan;
        use App\Models\ArchivedReport as Archive;
        use App\Services\ReportService;
        class AnalyzeActionPlanTest {
        """#
        let method = """
            private function createActionPlanWithoutRecommendation(): RbActionPlan
            {
                // Archive::find(0);
                $example = 'Archive::find(0)';
                Archive::query()->first();
                ReportService::create([]);
                return RbActionPlan::create([]);
            }
        """
        try write(header + "\n" + method + "\n}\n", to: root.appendingPathComponent(path))
        let start = header.components(separatedBy: "\n").count + 1
        let symbol = CodeGraphSymbol(id: "action-plan", name: "createActionPlanWithoutRecommendation",
                                     path: path, kind: "Method", line: start)
        let row = CodeGraphQuery.IndexedSymbol(
            symbol: symbol, content: method.replacingOccurrences(of: "\n", with: " "),
            endLine: start + method.components(separatedBy: "\n").count - 1
        )
        XCTAssertEqual(CodeGraphDatabase.references(in: [row], root: root), [
            CodeGraphTableReference(symbolID: symbol.id, table: CodeGraphTable(name: "history.archived_reports", connection: "reporting")),
            CodeGraphTableReference(symbolID: symbol.id, table: CodeGraphTable(name: "rb_action_plans", connection: nil))
        ])
    }

    func testGitNexusCallGraphAcrossStacksAndCheckouts() async throws {
        guard ProcessInfo.processInfo.environment["HERDY_TEST_GITNEXUS"] == "1" else {
            throw XCTSkip("Enable with HERDY_TEST_GITNEXUS=1 and GitNexus installed.")
        }

        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = CodeGraphIndex(registryHome: folder.appendingPathComponent("registry"))
        try await index.checkAvailability()

        let root = folder.appendingPathComponent("first/site", isDirectory: true)
        let nested = root.appendingPathComponent("packages/web", isDirectory: true)
        try write(#"{"require":{"laravel/framework":"^12.0"},"autoload":{"psr-4":{"App\\":"app/"}}}"#,
                  to: root.appendingPathComponent("composer.json"))
        try write(#"""
        <?php
        namespace App\Http\Controllers;
        use App\Services\InvoiceService;
        class InvoiceController {
            public function show() {
                // A comment before the first access.
                \DB::table('invoices')->first();
                return InvoiceService::formatInvoice();
            }
        }
        """#, to: root.appendingPathComponent("app/Http/Controllers/InvoiceController.php"))
        try write(#"""
        <?php
        namespace App\Services;
        class InvoiceService {
            public static function formatInvoice() {
                return \DB::connection('reporting')->select('SELECT * FROM sales.line_items');
            }
            public static function unrelated() {
                return \DB::table('unrelated')->get();
            }
        }
        """#, to: root.appendingPathComponent("app/Services/InvoiceService.php"))
        try write("export function quotedTotal() { return 42; }", to: root.appendingPathComponent("packages/shared/calc.ts"))
        try write("""
        import { quotedTotal } from '../shared/calc';
        export function renderTotal() { return quotedTotal(); }
        """, to: nested.appendingPathComponent("view.ts"))
        try write("""
        export function renderWidget() { return widgetText(); }
        function widgetText() { return 'widget'; }
        """, to: nested.appendingPathComponent("widget.js"))
        try write("""
        export function analyzeAIActionPlan() { return 1; }
        export function adjustActionPlan() { return 2; }
        /** Alur persetujuan pembayaran untuk pengguna. */
        export function approve() { return 3; }
        """, to: nested.appendingPathComponent("planning.ts"))
        try write("export function show() { return 1; }", to: nested.appendingPathComponent("a | \"b\".ts"))
        try write("export const GET = () => 'employees';", to: nested.appendingPathComponent("src/routes/employees/+server.ts"))
        try write("export const GET = () => 'reports';", to: nested.appendingPathComponent("src/routes/reports/+server.ts"))

        let declarations = (0..<55).map { "function overflowPart\($0)() { return \($0); }" }
        let calls = (0..<22).map { "overflowPart\($0)();" }
        let fanOut = (declarations + ["export function overflowRoot() {"] + calls + ["}"]).joined(separator: "\n")
        try write(fanOut, to: nested.appendingPathComponent("overflow.ts"))
        try await commitFixture(in: root)

        let resolved = try await index.worktree(for: nested.path)
        XCTAssertEqual(resolved, root.resolvingSymlinksInPath())
        let before = try await index.status(in: root)
        XCTAssertFalse(before.isAvailable)
        async let firstBuild: Void = index.refresh(in: root)
        async let sharedBuild: Void = index.refresh(in: resolved)
        _ = try await (firstBuild, sharedBuild)

        let fresh = try await index.status(in: root)
        XCTAssertTrue(fresh.isAvailable)
        XCTAssertNotNil(fresh.indexedAt)
        XCTAssertFalse(fresh.headDiffers)
        XCTAssertEqual(fresh.hasLocalChanges, false)

        let initialSymbols = try await index.browseSymbols(in: root)
        XCTAssertEqual(initialSymbols.symbols.count, 50)
        XCTAssertTrue(initialSymbols.isTruncated)
        let initialFocus = try XCTUnwrap(initialSymbols.symbols.first)
        XCTAssertEqual(initialFocus.name, "overflowRoot")
        let initialGraph = try await index.calls(for: initialFocus.id, in: root)
        XCTAssertFalse(initialGraph.callees.symbols.isEmpty)

        let handlers = try await index.search("GET", in: root).symbols.filter { $0.name == "GET" }
        XCTAssertEqual(handlers.map(\.displayName), ["GET /employees", "GET /reports"])
        XCTAssertEqual(Set(handlers.map(\.id)).count, 2)
        for handler in handlers {
            let graph = try await index.calls(for: handler.id, in: root)
            XCTAssertEqual(graph.focus, handler)
        }

        let php = try await index.search("SHOW", in: root)
        XCTAssertEqual(php.symbols.map(\.name), ["show", "show"])
        XCTAssertEqual(Set(php.symbols.map(\.id)).count, 2)
        let controller = try XCTUnwrap(php.symbols.first { $0.path.hasSuffix("InvoiceController.php") })
        let controllerGraph = try await index.calls(for: controller.id, in: root)
        XCTAssertEqual(controllerGraph.callers.symbols.map(\.name), [])
        XCTAssertEqual(controllerGraph.callees.symbols.map(\.name), ["formatInvoice"])
        XCTAssertEqual(controllerGraph.tableReferences, [
            CodeGraphTableReference(symbolID: controller.id, table: CodeGraphTable(name: "invoices", connection: nil)),
            CodeGraphTableReference(
                symbolID: try XCTUnwrap(controllerGraph.callees.symbols.first?.id),
                table: CodeGraphTable(name: "sales.line_items", connection: "reporting")
            )
        ])

        let typeScript = try await index.search("shared/calc", in: root)
        let crossPackageGraph = try await index.calls(for: XCTUnwrap(typeScript.symbols.first).id, in: root)
        XCTAssertEqual(crossPackageGraph.callers.symbols.map(\.path), ["packages/web/view.ts"])
        XCTAssertTrue(crossPackageGraph.callees.symbols.isEmpty)
        let javascript = try await index.search("renderWidget", in: root)
        let jsGraph = try await index.calls(for: XCTUnwrap(javascript.symbols.first).id, in: root)
        XCTAssertEqual(jsGraph.callees.symbols.map(\.name), ["widgetText"])
        let quotedFile = try await index.search(#"a | "b".ts"#, in: root)
        XCTAssertEqual(quotedFile.symbols.map(\.name), ["show"])

        let feature = try await index.search("Fitur analisa AI Rencana Aksi", in: root)
        let featureSymbol = try XCTUnwrap(feature.symbols.first)
        XCTAssertEqual(featureSymbol.name, "analyzeAIActionPlan")
        let featureGraph = try await index.calls(for: featureSymbol.id, in: root)
        XCTAssertEqual(featureGraph.focus, featureSymbol)
        let englishFeature = try await index.search("analyze action plan", in: root)
        XCTAssertEqual(englishFeature.symbols.first?.id, featureSymbol.id)
        let aiFeature = try await index.search("AI rencana aksi", in: root)
        XCTAssertEqual(aiFeature.symbols.map(\.name), ["analyzeAIActionPlan", "adjustActionPlan"])
        let documentation = try await index.search("alur persetujuan pembayaran", in: root)
        XCTAssertEqual(documentation.symbols.first?.name, "approve")
        let singleKeyword = try await index.search("Fitur alur", in: root)
        XCTAssertEqual(singleKeyword.symbols.first?.name, "approve")
        let unknownFeature = try await index.search("Fitur kalibrasi satelit", in: root)
        XCTAssertTrue(unknownFeature.symbols.isEmpty)

        let broadSearch = try await index.search("overflowPart", in: root)
        XCTAssertEqual(broadSearch.symbols.count, 50)
        XCTAssertTrue(broadSearch.isTruncated)
        let fanOutSearch = try await index.search("overflowRoot", in: root)
        let fanOutGraph = try await index.calls(for: XCTUnwrap(fanOutSearch.symbols.first).id, in: root)
        XCTAssertEqual(fanOutGraph.callees.symbols.count, 20)
        XCTAssertTrue(fanOutGraph.callees.isTruncated)

        let trackedChanges = try await git(["status", "--porcelain"], in: root)
        XCTAssertEqual(trackedChanges, "")

        let changedFile = nested.appendingPathComponent("widget.js")
        try write("export function localWidget() { return 1; }", to: changedFile)
        let dirty = try await index.status(in: root)
        XCTAssertEqual(dirty.hasLocalChanges, true)
        XCTAssertFalse(dirty.headDiffers)
        let beforeRefresh = try await index.search("localWidget", in: root)
        XCTAssertTrue(beforeRefresh.symbols.isEmpty)
        try await index.refresh(in: root)
        let afterRefresh = try await index.search("localWidget", in: root)
        XCTAssertEqual(afterRefresh.symbols.map(\.name), ["localWidget"])

        _ = try await git(["add", "."], in: root)
        _ = try await git(["-c", "user.name=Herdy Tests", "-c", "user.email=test@example.invalid", "commit", "-qm", "second"], in: root)
        let stale = try await index.status(in: root)
        XCTAssertTrue(stale.headDiffers)

        let other = folder.appendingPathComponent("second/site", isDirectory: true)
        try write("export function otherSite() { return 1; }", to: other.appendingPathComponent("app.ts"))
        try await commitFixture(in: other)
        try await index.refresh(in: other)
        let secondCheckout = try await index.search("otherSite", in: other)
        let firstCheckout = try await index.search("otherSite", in: root)
        XCTAssertEqual(secondCheckout.symbols.map(\.name), ["otherSite"])
        XCTAssertTrue(firstCheckout.symbols.isEmpty)
        let firstAfterSecond = try await index.search("formatInvoice", in: root)
        XCTAssertEqual(firstAfterSecond.symbols.map(\.name), ["formatInvoice"])

        let linkedWorktree = folder.appendingPathComponent("linked", isDirectory: true)
        _ = try await git(["worktree", "add", "-qb", "graph-fixture", linkedWorktree.path], in: root)
        try write("export function worktreeOnly() { return 1; }", to: linkedWorktree.appendingPathComponent("worktree.ts"))
        let linkedRoot = try await index.worktree(for: linkedWorktree.appendingPathComponent("packages/web").path)
        XCTAssertEqual(linkedRoot, linkedWorktree)
        try await index.refresh(in: linkedRoot)
        let linkedResult = try await index.search("worktreeOnly", in: linkedRoot)
        let primaryResult = try await index.search("worktreeOnly", in: root)
        XCTAssertEqual(linkedResult.symbols.map(\.name), ["worktreeOnly"])
        XCTAssertTrue(primaryResult.symbols.isEmpty)
    }

    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }

    private func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    private func commitFixture(in root: URL) async throws {
        _ = try await git(["init", "-q"], in: root)
        _ = try await git(["add", "."], in: root)
        _ = try await git(["-c", "user.name=Herdy Tests", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture"], in: root)
    }

    private func git(_ arguments: [String], in root: URL) async throws -> String {
        let result = try await DatabaseClientLocator.runProcessAsync(executable: "/usr/bin/git", arguments: ["-C", root.path] + arguments)
        guard result.exitCode == 0 else {
            throw CodeGraphError.commandFailed(String(decoding: result.stderr, as: UTF8.self))
        }
        return String(decoding: result.stdout, as: UTF8.self)
    }
}
