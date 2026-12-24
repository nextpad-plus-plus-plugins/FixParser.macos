// Dictionary.cpp — QuickFIX data-dictionary loading.
// macOS port: the Windows build parses with pugixml (vcpkg); this port uses
// the system libxml2 instead of vendoring a parser. The parsed model and all
// lookup behavior are unchanged.
#include "Dictionary.h"

#include <libxml/parser.h>
#include <libxml/tree.h>

#include <fstream>
#include <sstream>

namespace fixparser {

namespace {

std::string attr(xmlNodePtr node, const char *name, const char *dflt = "") {
    xmlChar *v = xmlGetProp(node, (const xmlChar *)name);
    if (!v) return dflt;
    std::string s((const char *)v);
    xmlFree(v);
    return s;
}

bool nameIs(xmlNodePtr node, const char *name) {
    return node->type == XML_ELEMENT_NODE &&
           xmlStrcmp(node->name, (const xmlChar *)name) == 0;
}

xmlNodePtr childNamed(xmlNodePtr parent, const char *name) {
    if (!parent) return nullptr;
    for (xmlNodePtr n = parent->children; n; n = n->next)
        if (nameIs(n, name)) return n;
    return nullptr;
}

} // namespace

std::optional<Dictionary> Dictionary::loadFromFile(const std::string &path) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return std::nullopt;
    std::ostringstream ss;
    ss << in.rdbuf();
    return loadFromString(ss.str());
}

std::optional<Dictionary> Dictionary::loadFromString(const std::string &xml) {
    Dictionary dict;
    if (!dict.parseBuffer(xml.data(), xml.size())) return std::nullopt;
    return dict;
}

bool Dictionary::parseBuffer(const char *data, std::size_t len) {
    // No network access, no entity expansion: plain tree parse of a local file.
    xmlDocPtr doc = xmlReadMemory(data, (int)len, "dictionary.xml", nullptr,
                                  XML_PARSE_NONET);
    if (!doc) return false;

    xmlNodePtr fix = xmlDocGetRootElement(doc);
    if (!fix || (!nameIs(fix, "fix") && !nameIs(fix, "fixt"))) {
        xmlFreeDoc(doc);
        return false;
    }

    // Build the id, e.g. "FIX.4.4" or "FIXT.1.1".
    {
        std::string type = attr(fix, "type", "FIX");
        std::string major = attr(fix, "major");
        std::string minor = attr(fix, "minor");
        id_ = type;
        if (!major.empty()) id_ += "." + major;
        if (!minor.empty()) id_ += "." + minor;
    }

    // Fields.
    if (xmlNodePtr fields = childNamed(fix, "fields")) {
        for (xmlNodePtr f = fields->children; f; f = f->next) {
            if (!nameIs(f, "field")) continue;
            FieldDef def;
            def.number = atoi(attr(f, "number", "0").c_str());
            def.name = attr(f, "name");
            def.type = attr(f, "type");
            if (def.number == 0) continue;
            for (xmlNodePtr v = f->children; v; v = v->next) {
                if (!nameIs(v, "value")) continue;
                std::string e = attr(v, "enum");
                std::string d = attr(v, "description");
                if (!e.empty()) def.values.emplace(std::move(e), std::move(d));
            }
            nameToNumber_[def.name] = def.number;
            byNumber_.emplace(def.number, std::move(def));
        }
    }

    // Messages.
    if (xmlNodePtr messages = childNamed(fix, "messages")) {
        for (xmlNodePtr m = messages->children; m; m = m->next) {
            if (!nameIs(m, "message")) continue;
            MessageDef def;
            def.name = attr(m, "name");
            def.msgType = attr(m, "msgtype");
            def.category = attr(m, "msgcat");
            if (def.msgType.empty()) continue;
            messages_[def.msgType] = std::move(def);
        }
    }

    xmlFreeDoc(doc);
    return !byNumber_.empty();
}

const FieldDef *Dictionary::field(int number) const {
    auto it = byNumber_.find(number);
    return it == byNumber_.end() ? nullptr : &it->second;
}

const FieldDef *Dictionary::field(const std::string &name) const {
    auto it = nameToNumber_.find(name);
    if (it == nameToNumber_.end()) return nullptr;
    return field(it->second);
}

std::string Dictionary::enumDescription(int fieldNumber, const std::string &value) const {
    const FieldDef *f = field(fieldNumber);
    if (!f) return {};
    auto it = f->values.find(value);
    return it == f->values.end() ? std::string{} : it->second;
}

std::string Dictionary::messageName(const std::string &msgType) const {
    auto it = messages_.find(msgType);
    return it == messages_.end() ? std::string{} : it->second.name;
}

} // namespace fixparser
