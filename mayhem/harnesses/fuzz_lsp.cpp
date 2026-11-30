// libFuzzer harness for the Fusion Language Server (editors/lsp/lsp.fu, transpiled to C++ by the
// freshly built fut in mayhem/build.sh).
//
// Input layout: byte 0 = cursor line, byte 1 = cursor character, the rest = the text of one Fusion
// source file. The harness frames a well-formed LSP session over JSON-RPC (Content-Length headers):
// initialize, textDocument/didOpen with the fuzzed text, then hover / definition / implementation /
// references / documentSymbol at the fuzzed position, didChange, shutdown and exit, and feeds it to
// FusionLanguageServer::serve() through std::cin exactly as the real server reads stdin.
// The text is JSON-escaped so the fuzzer explores the language server rather than malformed JSON
// framing (the JSON reader still parses every request).
//
// State: a fresh server per input; std::cin/std::cout buffers are swapped to per-input string
// streams and restored before returning. Responses are discarded. initialize sends
// "processId": null, so WatchClientProcess (a thread that exits the process) is never started.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <iostream>
#include <sstream>
#include <string>

#include "lsp.hpp"

namespace {

class FuzzLanguageServer : public FusionLanguageServer
{
protected:
	std::string readStdin(int length) const override
	{
		std::string result(length, '\0');
		std::cin.read(&result.front(), length);
		if (!std::cin)
			result.clear();
		return result;
	}
	void watchClientProcess(int) const override {}
	std::string_view getFileScheme() const override { return "file://"; }
};

std::string jsonEscape(const uint8_t *data, size_t size)
{
	std::string r;
	for (size_t i = 0; i < size; i++) {
		uint8_t c = data[i];
		if (c == '"' || c == '\\') {
			r += '\\';
			r += static_cast<char>(c);
		}
		else if (c < 0x20) {
			char buf[8];
			std::snprintf(buf, sizeof buf, "\\u%04x", c);
			r += buf;
		}
		else
			r += static_cast<char>(c);
	}
	return r;
}

void frame(std::string &out, const std::string &json)
{
	out += "Content-Length: " + std::to_string(json.size()) + "\r\n\r\n" + json;
}

} // namespace

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	if (size < 2)
		return -1;
	const std::string uri = "\"file:///fuzz/fuzz.fu\"";
	const std::string pos = ", \"position\": { \"line\": " + std::to_string(data[0])
		+ ", \"character\": " + std::to_string(data[1]) + " }";
	const std::string doc = "\"textDocument\": { \"uri\": " + uri + " }";
	const std::string text = jsonEscape(data + 2, size - 2);

	std::string session;
	frame(session, "{\"jsonrpc\": \"2.0\", \"id\": 1, \"method\": \"initialize\", \"params\": { \"processId\": null }}");
	frame(session, "{\"jsonrpc\": \"2.0\", \"method\": \"textDocument/didOpen\", \"params\": { \"textDocument\": { \"uri\": "
		+ uri + ", \"languageId\": \"fusion\", \"version\": 1, \"text\": \"" + text + "\" } }}");
	int id = 2;
	for (const char *method : { "textDocument/hover", "textDocument/definition", "textDocument/implementation",
			"textDocument/references" })
		frame(session, "{\"jsonrpc\": \"2.0\", \"id\": " + std::to_string(id++) + ", \"method\": \"" + method
			+ "\", \"params\": { " + doc + pos + ", \"context\": { \"includeDeclaration\": true } }}");
	frame(session, "{\"jsonrpc\": \"2.0\", \"id\": " + std::to_string(id++)
		+ ", \"method\": \"textDocument/documentSymbol\", \"params\": { " + doc + " }}");
	frame(session, "{\"jsonrpc\": \"2.0\", \"method\": \"textDocument/didChange\", \"params\": { \"textDocument\": { \"uri\": "
		+ uri + ", \"version\": 2 }, \"contentChanges\": [ { \"text\": \"" + text + "\" } ] }}");
	frame(session, "{\"jsonrpc\": \"2.0\", \"id\": " + std::to_string(id++) + ", \"method\": \"shutdown\", \"params\": { }}");
	frame(session, "{\"jsonrpc\": \"2.0\", \"method\": \"exit\", \"params\": { }}");

	std::istringstream in(session);
	std::ostringstream out;
	std::streambuf *oldIn = std::cin.rdbuf(in.rdbuf());
	std::streambuf *oldOut = std::cout.rdbuf(out.rdbuf());
	std::cin.clear();
	{
		FuzzLanguageServer server;
		server.serve();
	}
	std::cin.rdbuf(oldIn);
	std::cout.rdbuf(oldOut);
	std::cin.clear();
	std::cout.clear();
	return 0;
}
