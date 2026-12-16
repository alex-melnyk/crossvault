// A JSON object of strings, as flutter_secure_storage stores it on Windows
// (the DPAPI file) and Linux (the Secret Service item).
//
// This file is identical in
//   crossvault_windows/windows/fss_json.h
//   crossvault_linux/linux/fss_json.h
// Edit both together; a unit test in crossvault_linux checks that they match.

#ifndef CROSSVAULT_FSS_JSON_H_
#define CROSSVAULT_FSS_JSON_H_

#include <cstdint>
#include <map>
#include <optional>
#include <string>

namespace crossvault_fss_json {

namespace detail {

class Parser {
 public:
  explicit Parser(const std::string& text) : text_(text) {}

  // Parses `{"key": "value", ...}`. Members whose value is not a string are
  // skipped. Returns nullopt for anything that is not a JSON object.
  std::optional<std::map<std::string, std::string>> ParseObject() {
    std::map<std::string, std::string> result;
    SkipSpace();
    if (!Consume('{')) return std::nullopt;
    SkipSpace();
    if (Consume('}')) return Finish(result);
    for (;;) {
      SkipSpace();
      std::string key;
      if (!ParseString(&key)) return std::nullopt;
      SkipSpace();
      if (!Consume(':')) return std::nullopt;
      SkipSpace();
      if (Peek() == '"') {
        std::string value;
        if (!ParseString(&value)) return std::nullopt;
        result[key] = value;
      } else if (!SkipValue(0)) {
        return std::nullopt;
      }
      SkipSpace();
      if (Consume(',')) continue;
      if (Consume('}')) return Finish(result);
      return std::nullopt;
    }
  }

 private:
  std::optional<std::map<std::string, std::string>> Finish(
      std::map<std::string, std::string>& result) {
    SkipSpace();
    if (pos_ != text_.size()) return std::nullopt;
    return result;
  }

  char Peek() const { return pos_ < text_.size() ? text_[pos_] : '\0'; }

  bool Consume(char c) {
    if (Peek() != c || pos_ >= text_.size()) return false;
    ++pos_;
    return true;
  }

  void SkipSpace() {
    while (pos_ < text_.size() && (text_[pos_] == ' ' || text_[pos_] == '\t' ||
                                   text_[pos_] == '\n' || text_[pos_] == '\r')) {
      ++pos_;
    }
  }

  static void AppendUtf8(uint32_t cp, std::string* out) {
    if (cp < 0x80) {
      out->push_back(static_cast<char>(cp));
    } else if (cp < 0x800) {
      out->push_back(static_cast<char>(0xC0 | (cp >> 6)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else if (cp < 0x10000) {
      out->push_back(static_cast<char>(0xE0 | (cp >> 12)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    } else {
      out->push_back(static_cast<char>(0xF0 | (cp >> 18)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 12) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | ((cp >> 6) & 0x3F)));
      out->push_back(static_cast<char>(0x80 | (cp & 0x3F)));
    }
  }

  bool ParseHex4(uint32_t* value) {
    if (pos_ + 4 > text_.size()) return false;
    uint32_t v = 0;
    for (int i = 0; i < 4; ++i) {
      const char c = text_[pos_++];
      v <<= 4;
      if (c >= '0' && c <= '9') {
        v |= static_cast<uint32_t>(c - '0');
      } else if (c >= 'a' && c <= 'f') {
        v |= static_cast<uint32_t>(c - 'a' + 10);
      } else if (c >= 'A' && c <= 'F') {
        v |= static_cast<uint32_t>(c - 'A' + 10);
      } else {
        return false;
      }
    }
    *value = v;
    return true;
  }

  bool ParseString(std::string* out) {
    if (!Consume('"')) return false;
    while (pos_ < text_.size()) {
      const char c = text_[pos_++];
      if (c == '"') return true;
      if (static_cast<unsigned char>(c) < 0x20) return false;
      if (c != '\\') {
        out->push_back(c);
        continue;
      }
      if (pos_ >= text_.size()) return false;
      const char e = text_[pos_++];
      switch (e) {
        case '"': out->push_back('"'); break;
        case '\\': out->push_back('\\'); break;
        case '/': out->push_back('/'); break;
        case 'b': out->push_back('\b'); break;
        case 'f': out->push_back('\f'); break;
        case 'n': out->push_back('\n'); break;
        case 'r': out->push_back('\r'); break;
        case 't': out->push_back('\t'); break;
        case 'u': {
          uint32_t cp = 0;
          if (!ParseHex4(&cp)) return false;
          if (cp >= 0xD800 && cp <= 0xDBFF && pos_ + 6 <= text_.size() &&
              text_[pos_] == '\\' && text_[pos_ + 1] == 'u') {
            const size_t save = pos_;
            pos_ += 2;
            uint32_t low = 0;
            if (ParseHex4(&low) && low >= 0xDC00 && low <= 0xDFFF) {
              cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
            } else {
              pos_ = save;
            }
          }
          // A lone surrogate becomes U+FFFD, as Dart's UTF-8 encoder does.
          if (cp >= 0xD800 && cp <= 0xDFFF) cp = 0xFFFD;
          AppendUtf8(cp, out);
          break;
        }
        default:
          return false;
      }
    }
    return false;
  }

  bool SkipValue(int depth) {
    if (depth > 64) return false;
    SkipSpace();
    const char c = Peek();
    if (c == '"') {
      std::string ignored;
      return ParseString(&ignored);
    }
    if (c == '{' || c == '[') {
      const char close = c == '{' ? '}' : ']';
      ++pos_;
      SkipSpace();
      if (Consume(close)) return true;
      for (;;) {
        SkipSpace();
        if (c == '{') {
          std::string ignored;
          if (!ParseString(&ignored)) return false;
          SkipSpace();
          if (!Consume(':')) return false;
        }
        if (!SkipValue(depth + 1)) return false;
        SkipSpace();
        if (Consume(',')) continue;
        return Consume(close);
      }
    }
    // A number or a literal.
    const size_t start = pos_;
    while (pos_ < text_.size()) {
      const char d = text_[pos_];
      if ((d >= '0' && d <= '9') || (d >= 'a' && d <= 'z') || d == '-' ||
          d == '+' || d == '.' || d == 'E') {
        ++pos_;
      } else {
        break;
      }
    }
    return pos_ > start;
  }

  const std::string& text_;
  size_t pos_ = 0;
};

}  // namespace detail

// Parses a JSON object; members whose value is not a string are skipped.
// Returns nullopt when `text` is not a JSON object.
inline std::optional<std::map<std::string, std::string>> ParseObject(
    const std::string& text) {
  return detail::Parser(text).ParseObject();
}

// Serializes `{"key": "value", ...}` with the strings as UTF-8. Only `"`,
// `\` and control characters are escaped, like Dart's jsonEncode.
inline std::string SerializeObject(
    const std::map<std::string, std::string>& object) {
  static const char kHex[] = "0123456789abcdef";
  auto append = [](const std::string& text, std::string* out) {
    out->push_back('"');
    for (const char c : text) {
      const unsigned char u = static_cast<unsigned char>(c);
      switch (c) {
        case '"': out->append("\\\""); break;
        case '\\': out->append("\\\\"); break;
        case '\b': out->append("\\b"); break;
        case '\f': out->append("\\f"); break;
        case '\n': out->append("\\n"); break;
        case '\r': out->append("\\r"); break;
        case '\t': out->append("\\t"); break;
        default:
          if (u < 0x20) {
            out->append("\\u00");
            out->push_back(kHex[u >> 4]);
            out->push_back(kHex[u & 0xF]);
          } else {
            out->push_back(c);
          }
      }
    }
    out->push_back('"');
  };
  std::string out = "{";
  bool first = true;
  for (const auto& [key, value] : object) {
    if (!first) out.push_back(',');
    first = false;
    append(key, &out);
    out.push_back(':');
    append(value, &out);
  }
  out.push_back('}');
  return out;
}

}  // namespace crossvault_fss_json

#endif  // CROSSVAULT_FSS_JSON_H_
