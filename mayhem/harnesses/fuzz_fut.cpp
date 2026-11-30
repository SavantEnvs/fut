// libFuzzer harness for the Fusion transpiler (libfut.cpp).
//
// The input is one Fusion source file. It goes through the same sequence as fut.cpp main():
// FuParser::parse -> (no errors) FuSema::process -> (no errors) FuConsoleHost::emit for each
// language in FUT_LANGS (a comma-separated list chosen at compile time; empty = parse+sema only).
// fut never runs Sema after a parse error nor a generator after a Sema error, so neither do we.
// Every object (host, parser, sema, system, program) is fresh per input and per language:
// nothing is kept across inputs. Generated code goes to an in-memory stream, so no files are written.
#include <cstddef>
#include <cstdint>
#include <memory>
#include <sstream>
#include <string>
#include <string_view>

#include "libfut.hpp"

#ifndef FUT_LANGS
#define FUT_LANGS ""
#endif

namespace {

class FuzzHost : public FuConsoleHost
{
	std::ostringstream out;
protected:
	std::string_view toDirectory(std::string_view path) override { return path; }
public:
	void reportError(std::string_view, int, int, int, std::string_view) override { setErrors(true); }
	std::ostream *createFile(std::string_view, std::string_view) override
	{
		out.str(std::string());
		out.clear();
		return &out;
	}
	void closeFile() override {}
};

// Parse + Sema (+ optionally emit `lang`). Returns false if parsing or Sema reported errors.
bool transpile(const uint8_t *data, size_t size, std::string_view lang)
{
	FuzzHost host;
	FuParser parser;
	FuSema sema;
	parser.setHost(&host);
	sema.setHost(&host);
	std::shared_ptr<FuSystem> system = FuSystem::new_();
	FuProgram program;
	program.init(system.get(), system.get(), &host);
	parser.parse("fuzz.fu", data, static_cast<int>(size));
	if (host.hasErrors())
		return false;
	sema.process();
	if (host.hasErrors())
		return false;
	if (!lang.empty())
		host.emit(&program, lang, "", "out");
	return true;
}

} // namespace

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
	std::string_view langs = FUT_LANGS;
	if (langs.empty()) {
		transpile(data, size, "");
		return 0;
	}
	for (;;) {
		size_t comma = langs.find(',');
		std::string_view lang = langs.substr(0, comma);
		if (!transpile(data, size, lang))
			return 0; // parse/sema errors do not depend on the language
		if (comma == std::string_view::npos)
			break;
		langs.remove_prefix(comma + 1);
	}
	return 0;
}
