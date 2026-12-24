import Foundation
import Testing
@testable import MitmTroll

func option(_ type: String, default value: [String], choices: [String]? = nil) -> AddonOption {
    AddonOption(name: "test", type: type, default: value, help: "", choices: choices)
}

struct AddonOptionTests {
    @Test func kinds() {
        #expect(option("bool", default: ["true"]).kind == .bool)
        #expect(option("optional int", default: []).kind == .int)
        #expect(option("sequence of str", default: []).kind == .list)
        #expect(option("optional str", default: []).kind == .text)
        #expect(option("str", default: ["a"], choices: ["a", "b"]).kind == .choice(["a", "b"]))
        #expect(option("float", default: ["0.5"]).kind == .unsupported)
    }

    /// mitmproxy's --set raises for e.g. a float, so its value can't come from the window.
    @Test func unsupportedTypesKeepTheirDefault() {
        #expect(option("float", default: ["0.5"]).values(from: "0.5") == .success(nil))
        #expect(option("float", default: ["0.5"]).accepts(["0.7"]) == false)
    }

    @Test func theDefaultIsNotSaved() {
        #expect(option("int", default: ["24"]).values(from: " 24 ") == .success(nil))
        #expect(option("sequence of str", default: ["a", "b"]).values(from: "a\n\n b \n") == .success(nil))
        #expect(option("optional str", default: []).values(from: "  ") == .success(nil))
    }

    @Test func listsTakeOneItemPerLine() {
        #expect(option("sequence of str", default: []).values(from: "a\r\nb\n") == .success(["a", "b"]))
    }

    @Test func numbersAreChecked() {
        #expect(option("int", default: ["24"]).values(from: "-3") == .success(["-3"]))
        #expect(option("int", default: ["24"]).values(from: "abc") == .failure(.init(message: "Not a whole number.")))
    }

    /// mitmproxy makes a list empty and an optional value None, but needs the others.
    @Test func emptyIsAllowedForListsAndOptionalValues() {
        #expect(option("sequence of str", default: ["a"]).values(from: "") == .success([]))
        #expect(option("optional int", default: ["5"]).values(from: " ") == .success([]))
        #expect(option("sequence of str", default: ["a"]).accepts([]))
        #expect(option("int", default: ["24"]).values(from: "") == .failure(.init(message: "Can't be empty.")))
        #expect(option("int", default: ["24"]).accepts([]) == false)
    }

    /// E.g. a saved value that the addon no longer offers.
    @Test func choicesAreChecked() {
        #expect(option("str", default: ["a"], choices: ["a", "b"]).values(from: "c")
            == .failure(.init(message: "Not one of the choices.")))
    }

    @Test func aPlainStringMayBeEmpty() {
        #expect(option("str", default: ["x"]).values(from: "") == .success([""]))
    }

    @Test func savedValuesAreCheckedAgainstTheCurrentType() {
        #expect(option("int", default: ["1"]).accepts(["abc"]) == false)
        #expect(option("bool", default: ["true"]).accepts(["false"]))
        #expect(option("str", default: ["a"], choices: ["a", "b"]).accepts(["c"]) == false)
    }

    @Test func readsTheListerOutput() throws {
        let output = """
            [12:00:00.000] Loading script /x/ListAddonOptions.py

            MITMTROLL-OPTIONS {}
            Output of A without a newline
            MITMTROLL-OPTIONS {"/a/A.py": {"options": [{"name": "a_hosts", "type": "sequence of str", \
            "default": ["x"], "help": "Hosts.", "choices": null}]}}

            MITMTROLL-OPTIONS {"/a/B.py": {"error": "SyntaxError: bad"}}

            """
        let lists = try #require(AddonOptionReader.parse(Data(output.utf8)))
        #expect(lists["/a/A.py"] == .options([AddonOption(
            name: "a_hosts", type: "sequence of str", default: ["x"], help: "Hosts.", choices: nil)]))
        #expect(lists["/a/B.py"] == .failed("SyntaxError: bad"))
        #expect(lists.count == 2)
        // It started, but no addon got done.
        #expect(AddonOptionReader.parse(Data("MITMTROLL-OPTIONS {}\n".utf8)) == [:])
        #expect(AddonOptionReader.parse(Data("Traceback ...".utf8)) == nil)
    }
}
