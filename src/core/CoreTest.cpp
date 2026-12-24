// CoreTest.cpp — exercises the portable core plus the libxml2 Dictionary
// rewrite against the real bundled QuickFIX dictionaries. Run via ctest with
// the dictionaries dir as argv[1]. Exit code = number of failures.
#include "DelimiterNormalizer.h"
#include "Dictionary.h"
#include "DictionaryCache.h"
#include "DictionarySelector.h"
#include "FieldRenderer.h"
#include "FixParser.h"
#include "FixTokenizer.h"
#include "MessageFramer.h"
#include "PrettyPrinter.h"

#include <cstdio>
#include <string>

using namespace fixparser;

static int g_fail = 0;
#define CHECK(cond) do { \
    if (!(cond)) { ++g_fail; std::fprintf(stderr, "FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); } \
} while (0)

int main(int argc, char **argv) {
    std::string dictDir = argc > 1 ? argv[1] : "resources/dictionaries";

    // Pipe-delimited NewOrderSingle, FIX.4.4.
    const std::string pipeMsg =
        "8=FIX.4.4|9=100|35=D|49=SENDER|56=TARGET|34=2|11=ORD1|55=IBM|54=1|38=100|40=2|44=25.5|10=127|";

    // Delimiter normalization.
    NormalizedFix norm = DelimiterNormalizer::normalize(pipeMsg);
    CHECK(norm.confidence != DetectionConfidence::None);
    CHECK(norm.canonical.find('|') == std::string::npos);
    CHECK(norm.canonical.find('\x01') != std::string::npos);

    // Tokenizer.
    TokenResult toks = FixTokenizer::tokenize(norm.canonical);
    CHECK(toks.errors.empty());
    CHECK(toks.fields.size() == 13);
    CHECK(toks.fields[0].tag == 8 && toks.fields[0].value == "FIX.4.4");

    // Dictionary (libxml2 rewrite) on the real FIX44.xml.
    auto dict = Dictionary::loadFromFile(dictDir + "/FIX44.xml");
    CHECK(dict.has_value());
    if (dict) {
        CHECK(dict->id() == "FIX.4.4");
        const FieldDef *f35 = dict->field(35);
        CHECK(f35 && f35->name == "MsgType");
        CHECK(dict->messageName("D") == "NewOrderSingle");
        CHECK(dict->enumDescription(54, "1") == "BUY");
        CHECK(dict->fieldCount() > 400);
    }

    // Full semantic parse.
    DictionaryCache cache(dictDir);
    const Dictionary *d = cache.forMessage("FIX.4.4");
    CHECK(d != nullptr);
    ParseResult r = FixParser::parse(pipeMsg, d);
    CHECK(r.isFix);
    CHECK(r.beginString == "FIX.4.4");
    CHECK(r.msgType == "D");
    CHECK(r.msgTypeName == "NewOrderSingle");

    // Named field made it into the rendered output.
    std::string tip = FieldRenderer::toCalltip(r);
    CHECK(tip.find("MsgType: D (NewOrderSingle)") != std::string::npos);

    // FIXT selection: admin vs app message.
    CHECK(DictionarySelector::selectFile("FIXT.1.1", "", true) == "FIXT11.xml");
    CHECK(DictionarySelector::selectFile("FIXT.1.1", "9", false) == "FIX50SP2.xml");

    // Framer: two messages in one canonical stream.
    std::string two = norm.canonical + norm.canonical;
    auto bounds = MessageFramer::findBoundaries(two);
    CHECK(bounds.size() == 2);

    // Pretty-printer round trip.
    std::string pretty = PrettyPrinter::formatOne(norm.canonical);
    CHECK(pretty.find("8=FIX.4.4|") == 0);
    CHECK(pretty.find('\x01') == std::string::npos);

    // Non-FIX text stays non-FIX.
    ParseResult nr = FixParser::parse("hello world, not fix at all", nullptr);
    CHECK(!nr.isFix);

    if (g_fail == 0)
        std::printf("FixParser core tests: ALL PASS\n");
    else
        std::printf("FixParser core tests: %d FAILURE(S)\n", g_fail);
    return g_fail;
}
