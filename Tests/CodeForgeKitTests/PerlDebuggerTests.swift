import XCTest
@testable import CodeForgeKit

final class PerlDebuggerTests: XCTestCase {
    /// A debugging session as Kryndev runs it: `perl -d` with the module, a breakpoint, the variables there, a step, the end.
    /// The client is a short Perl script, so the test needs nothing but perl.
    func testBreakpointLocalsStepAndExit() throws {
        guard let perl = ["/usr/bin/perl", "/opt/homebrew/bin/perl", "/usr/local/bin/perl"].first(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("perl isn't installed")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("lib"), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        try """
            use strict;
            use lib 'lib';
            use Shapes;
            my @radii = (1, 2);
            my %area;
            for my $r (@radii) {
                $area{$r} = Shapes::square($r);
            }
            print "done\\n";

            """.write(to: folder.appendingPathComponent("main.pl"), atomically: true, encoding: .utf8)
        try "package Shapes;\nsub square {\n    my ($n) = @_;\n    return $n * $n;\n}\n1;\n"
            .write(to: folder.appendingPathComponent("lib/Shapes.pm"), atomically: true, encoding: .utf8)
        let module = try PerlDebugger.install(in: folder.appendingPathComponent("debugger"))
        XCTAssertEqual(try String(contentsOf: module, encoding: .utf8), PerlDebugger.source)
        // Writes one line per answer: "stopped <reason> <file>:<line>", "locals …", "exited <code>", "output …".
        let client = #"""
            use strict; use IO::Socket::INET; use JSON::PP; use IPC::Open3;
            my ($perl, $main, $module_line) = @ARGV;
            local $ENV{PERL5DB} = $ENV{KRYNDEV_PERL5DB};
            my $pid = open3(my $in, my $out, undef, $perl, '-d', $main);
            my $first = <$out>;
            my ($port) = $first =~ /listening at: 127\.0\.0\.1:(\d+)/ or die "no address: $first";
            my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port) or die $!;
            my ($seq, $buffer) = (1, '');
            my $json = JSON::PP->new->canonical;
            sub send_request { my $body = $json->encode({ seq => $seq++, type => 'request', command => $_[0], arguments => $_[1] // {} });
                               print $s "Content-Length: " . length($body) . "\r\n\r\n$body" }
            sub next_message { while (1) { if ($buffer =~ /^Content-Length: (\d+)\r\n\r\n/ && length($buffer) >= length($&) + $1) {
                                   my $m = substr($buffer, length($&), $1); substr($buffer, 0, length($&) + $1) = ''; return $json->decode($m) }
                               sysread($s, my $chunk, 65536) or return; $buffer .= $chunk } }
            sub wait_for { my ($type, $name) = @_; while (my $m = next_message()) { return $m if $m->{type} eq $type && ($m->{event} // $m->{command}) eq $name } }
            send_request('initialize'); send_request('launch', { program => $main });
            wait_for(event => 'initialized');
            send_request('setBreakpoints', { source => { path => $ARGV[3] }, breakpoints => [ { line => $module_line } ] });
            send_request('configurationDone');
            for my $step ('stepOut', 'continue', 'continue') {
                my $stop = wait_for(event => 'stopped') or last;
                send_request('stackTrace', { threadId => 1 });
                my $frame = wait_for(response => 'stackTrace')->{body}{stackFrames}[0];
                send_request('variables', { variablesReference => 1 });
                my $locals = wait_for(response => 'variables')->{body}{variables};
                print "stopped $stop->{body}{reason} " . ($frame->{source}{path} =~ s{.*/}{}r) . ":$frame->{line}\n";
                print "locals " . join(', ', map { "$_->{name}=$_->{value}" } @$locals) . "\n";
                send_request($step, { threadId => 1 });
            }
            my $exit = wait_for(event => 'exited');
            print "exited $exit->{body}{exitCode}\n";
            waitpid($pid, 0);
            print "output " . join('', <$out>);
            """#
        let process = Process()
        process.executableURL = URL(fileURLWithPath: perl)
        process.arguments = ["-e", client, perl, "main.pl", "4", folder.appendingPathComponent("lib/Shapes.pm").path]
        process.currentDirectoryURL = folder
        process.environment = ProcessInfo.processInfo.environment.merging(["KRYNDEV_PERL5DB": PerlDebugger.environment(module: module)["PERL5DB"]!]) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        let lines = output.components(separatedBy: "\n")
        // The breakpoint in lib/Shapes.pm (a module found through `use lib`), with the sub's variables and arguments.
        XCTAssertTrue(lines.contains("stopped breakpoint Shapes.pm:4"), output)
        XCTAssertTrue(lines.contains("locals $n=1, @_=ARRAY(1 items)"), output)
        // Step Out returns to the loop in main.pl, where @radii and %area are; $r is the loop's variable.
        XCTAssertTrue(lines.contains { $0.hasPrefix("stopped step main.pl:7") || $0.hasPrefix("stopped step main.pl:6") }, output)
        XCTAssertTrue(lines.contains { $0.hasPrefix("locals @radii=ARRAY(2 items), %area=HASH(") }, output)
        XCTAssertTrue(lines.contains("stopped breakpoint Shapes.pm:4"), output)
        XCTAssertTrue(lines.contains("exited 0"), output)
        XCTAssertTrue(output.contains("output done"), output)
    }
}

final class PerlLocationTests: XCTestCase {
    func testOptionsThenShellThenStandardInstall() {
        let present: Set<String> = ["/Users/me/perl5/perlbrew/perls/perl-5.38.2/bin/perl", "/opt/homebrew/bin/perl", "/usr/bin/perl"]
        let exists = { present.contains($0) }
        let standard = ["/opt/homebrew/bin/perl", "/usr/local/bin/perl", "/usr/bin/perl"]
        let brewed = "/Users/me/perl5/perlbrew/perls/perl-5.38.2/bin/perl"
        // The active perlbrew perl, as the shell finds it, comes before Homebrew's.
        XCTAssertEqual(PerlLocation.choose(setting: nil, shell: brewed, standard: standard, isExecutable: exists), brewed)
        XCTAssertEqual(PerlLocation.choose(setting: "  ", shell: nil, standard: standard, isExecutable: exists), "/opt/homebrew/bin/perl")
        // A perl set in Options wins, and one that isn't there isn't swapped for another.
        XCTAssertEqual(PerlLocation.choose(setting: "/usr/bin/perl", shell: brewed, standard: standard, isExecutable: exists), "/usr/bin/perl")
        XCTAssertNil(PerlLocation.choose(setting: "/nowhere/perl", shell: brewed, standard: standard, isExecutable: exists))
        XCTAssertEqual(PerlLocation.choose(setting: "~/x", shell: nil, standard: [], isExecutable: { $0 == NSHomeDirectory() + "/x" }), NSHomeDirectory() + "/x")
        XCTAssertEqual(PerlLocation.path(fromShellOutput: "Welcome!\n/Users/me/perl5/perlbrew/perls/perl-5.38.2/bin/perl\n"), brewed)
        XCTAssertNil(PerlLocation.path(fromShellOutput: "perl not found\n"))
    }
}
