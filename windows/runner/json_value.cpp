#include "json_value.h"

#include <charconv>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <utility>

namespace lg_json {

namespace {

constexpr int kMaxNestingDepth = 64;

bool IsJsonWhitespace(char ch) {
  return ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n';
}

bool IsDigit(char ch) {
  return ch >= '0' && ch <= '9';
}

int HexDigitValue(char ch) {
  if (ch >= '0' && ch <= '9') return ch - '0';
  if (ch >= 'a' && ch <= 'f') return 10 + (ch - 'a');
  if (ch >= 'A' && ch <= 'F') return 10 + (ch - 'A');
  return -1;
}

void AppendCodePointUtf8(uint32_t cp, std::string* out) {
  if (cp <= 0x7Fu) {
    out->push_back(static_cast<char>(cp));
  } else if (cp <= 0x7FFu) {
    out->push_back(static_cast<char>(0xC0u | ((cp >> 6) & 0x1Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0xFFFFu) {
    out->push_back(static_cast<char>(0xE0u | ((cp >> 12) & 0x0Fu)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  } else if (cp <= 0x10FFFFu) {
    out->push_back(static_cast<char>(0xF0u | ((cp >> 18) & 0x07u)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 12) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | ((cp >> 6) & 0x3Fu)));
    out->push_back(static_cast<char>(0x80u | (cp & 0x3Fu)));
  }
}

class Parser {
 public:
  explicit Parser(std::string_view input) : input_(input) {
    if (input_.size() >= 3 &&
        static_cast<unsigned char>(input_[0]) == 0xEFu &&
        static_cast<unsigned char>(input_[1]) == 0xBBu &&
        static_cast<unsigned char>(input_[2]) == 0xBFu) {
      pos_ = 3;
    }
  }

  bool ParseRoot(Value* out) {
    SkipWhitespace();
    if (!ParseValue(out, 0)) {
      return false;
    }
    SkipWhitespace();
    return pos_ == input_.size();
  }

 private:
  void SkipWhitespace() {
    while (pos_ < input_.size() && IsJsonWhitespace(input_[pos_])) {
      ++pos_;
    }
  }

  bool ConsumeChar(char expected) {
    if (pos_ < input_.size() && input_[pos_] == expected) {
      ++pos_;
      return true;
    }
    return false;
  }

  bool ParseHex4(uint16_t* out) {
    if (pos_ + 4 > input_.size()) {
      return false;
    }
    uint16_t value = 0;
    for (int i = 0; i < 4; ++i) {
      const int digit = HexDigitValue(input_[pos_ + static_cast<size_t>(i)]);
      if (digit < 0) {
        return false;
      }
      value = static_cast<uint16_t>((value << 4) | digit);
    }
    pos_ += 4;
    *out = value;
    return true;
  }

  bool ParseRawString(std::string* out) {
    if (!ConsumeChar('"')) {
      return false;
    }
    std::string result;
    while (pos_ < input_.size()) {
      const unsigned char uch = static_cast<unsigned char>(input_[pos_++]);
      if (uch == '"') {
        *out = std::move(result);
        return true;
      }
      if (uch < 0x20u) {
        return false;  // Unescaped control characters are illegal per RFC 8259.
      }
      if (uch != '\\') {
        result.push_back(static_cast<char>(uch));
        continue;
      }
      if (pos_ >= input_.size()) {
        return false;
      }
      const char esc = input_[pos_++];
      switch (esc) {
        case '"':
          result.push_back('"');
          break;
        case '\\':
          result.push_back('\\');
          break;
        case '/':
          result.push_back('/');
          break;
        case 'b':
          result.push_back('\b');
          break;
        case 'f':
          result.push_back('\f');
          break;
        case 'n':
          result.push_back('\n');
          break;
        case 'r':
          result.push_back('\r');
          break;
        case 't':
          result.push_back('\t');
          break;
        case 'u': {
          uint16_t unit = 0;
          if (!ParseHex4(&unit)) {
            return false;
          }
          uint32_t cp = unit;
          if (unit >= 0xD800u && unit <= 0xDBFFu) {
            // High surrogate must be followed by \uXXXX low surrogate.
            if (pos_ + 2 > input_.size() || input_[pos_] != '\\' ||
                input_[pos_ + 1] != 'u') {
              return false;
            }
            pos_ += 2;
            uint16_t low = 0;
            if (!ParseHex4(&low) || low < 0xDC00u || low > 0xDFFFu) {
              return false;
            }
            cp = 0x10000u +
                 ((static_cast<uint32_t>(unit - 0xD800u) << 10) |
                  static_cast<uint32_t>(low - 0xDC00u));
          } else if (unit >= 0xDC00u && unit <= 0xDFFFu) {
            return false;  // Unpaired low surrogate.
          }
          AppendCodePointUtf8(cp, &result);
          break;
        }
        default:
          return false;
      }
    }
    return false;
  }

  bool ParseNumber(Value* out) {
    const size_t start = pos_;
    if (pos_ < input_.size() && input_[pos_] == '-') {
      ++pos_;
    }
    if (pos_ >= input_.size()) {
      return false;
    }
    if (input_[pos_] == '0') {
      ++pos_;
    } else if (input_[pos_] >= '1' && input_[pos_] <= '9') {
      ++pos_;
      while (pos_ < input_.size() && IsDigit(input_[pos_])) {
        ++pos_;
      }
    } else {
      return false;
    }

    if (pos_ < input_.size() && input_[pos_] == '.') {
      ++pos_;
      if (pos_ >= input_.size() || !IsDigit(input_[pos_])) {
        return false;
      }
      while (pos_ < input_.size() && IsDigit(input_[pos_])) {
        ++pos_;
      }
    }

    if (pos_ < input_.size() && (input_[pos_] == 'e' || input_[pos_] == 'E')) {
      ++pos_;
      if (pos_ < input_.size() &&
          (input_[pos_] == '+' || input_[pos_] == '-')) {
        ++pos_;
      }
      if (pos_ >= input_.size() || !IsDigit(input_[pos_])) {
        return false;
      }
      while (pos_ < input_.size() && IsDigit(input_[pos_])) {
        ++pos_;
      }
    }

    double parsed = 0.0;
    const char* begin = input_.data() + start;
    const char* end = input_.data() + pos_;
    const auto res = std::from_chars(begin, end, parsed);
    if (res.ec != std::errc{} || res.ptr != end || !std::isfinite(parsed)) {
      return false;
    }
    *out = Value::Number(parsed);
    return true;
  }

  bool ParseLiteral(std::string_view literal) {
    if (pos_ + literal.size() > input_.size()) {
      return false;
    }
    if (input_.substr(pos_, literal.size()) != literal) {
      return false;
    }
    pos_ += literal.size();
    return true;
  }

  bool ParseArray(Value* out, int depth) {
    if (depth >= kMaxNestingDepth || !ConsumeChar('[')) {
      return false;
    }
    Value arr = Value::Array();
    SkipWhitespace();
    if (ConsumeChar(']')) {
      *out = std::move(arr);
      return true;
    }
    while (true) {
      SkipWhitespace();
      Value elem;
      if (!ParseValue(&elem, depth + 1)) {
        return false;
      }
      arr.PushBack(std::move(elem));
      SkipWhitespace();
      if (ConsumeChar(']')) {
        *out = std::move(arr);
        return true;
      }
      if (!ConsumeChar(',')) {
        return false;
      }
    }
  }

  bool ParseObject(Value* out, int depth) {
    if (depth >= kMaxNestingDepth || !ConsumeChar('{')) {
      return false;
    }
    Value obj = Value::Object();
    SkipWhitespace();
    if (ConsumeChar('}')) {
      *out = std::move(obj);
      return true;
    }
    while (true) {
      SkipWhitespace();
      std::string key;
      if (!ParseRawString(&key)) {
        return false;
      }
      SkipWhitespace();
      if (!ConsumeChar(':')) {
        return false;
      }
      SkipWhitespace();
      Value val;
      if (!ParseValue(&val, depth + 1)) {
        return false;
      }
      obj.Set(std::move(key), std::move(val));
      SkipWhitespace();
      if (ConsumeChar('}')) {
        *out = std::move(obj);
        return true;
      }
      if (!ConsumeChar(',')) {
        return false;
      }
    }
  }

  bool ParseValue(Value* out, int depth) {
    if (pos_ >= input_.size()) {
      return false;
    }
    const char ch = input_[pos_];
    if (ch == '{') return ParseObject(out, depth);
    if (ch == '[') return ParseArray(out, depth);
    if (ch == '"') {
      std::string s;
      if (!ParseRawString(&s)) {
        return false;
      }
      *out = Value::String(std::move(s));
      return true;
    }
    if (ch == 't') {
      if (!ParseLiteral("true")) return false;
      *out = Value::Bool(true);
      return true;
    }
    if (ch == 'f') {
      if (!ParseLiteral("false")) return false;
      *out = Value::Bool(false);
      return true;
    }
    if (ch == 'n') {
      if (!ParseLiteral("null")) return false;
      *out = Value::Null();
      return true;
    }
    if (ch == '-' || IsDigit(ch)) {
      return ParseNumber(out);
    }
    return false;
  }

  std::string_view input_;
  size_t pos_ = 0;
};

void AppendIndent(std::string* out, int spaces) {
  if (spaces > 0) {
    out->append(static_cast<size_t>(spaces), ' ');
  }
}

void SerializeImpl(const Value& value,
                   bool pretty,
                   int indent_spaces,
                   int depth,
                   std::string* out) {
  switch (value.type()) {
    case Value::Type::kNull:
      *out += "null";
      break;
    case Value::Type::kBool:
      *out += value.AsBool() ? "true" : "false";
      break;
    case Value::Type::kNumber: {
      const double n = value.AsNumber();
      if (!std::isfinite(n)) {
        *out += "null";
        break;
      }
      char buf[64] = {};
      const auto res = std::to_chars(buf, buf + sizeof(buf), n);
      if (res.ec == std::errc{}) {
        out->append(buf, static_cast<size_t>(res.ptr - buf));
      } else {
        *out += "0";
      }
      break;
    }
    case Value::Type::kString:
      out->push_back('"');
      *out += EscapeString(value.AsString());
      out->push_back('"');
      break;
    case Value::Type::kArray: {
      const auto& arr = value.AsArray();
      if (arr.empty()) {
        *out += "[]";
        break;
      }
      out->push_back('[');
      if (pretty) out->push_back('\n');
      for (size_t i = 0; i < arr.size(); ++i) {
        if (pretty) AppendIndent(out, (depth + 1) * indent_spaces);
        SerializeImpl(arr[i], pretty, indent_spaces, depth + 1, out);
        if (i + 1 < arr.size()) out->push_back(',');
        if (pretty) out->push_back('\n');
      }
      if (pretty) AppendIndent(out, depth * indent_spaces);
      out->push_back(']');
      break;
    }
    case Value::Type::kObject: {
      const auto& obj = value.AsObject();
      if (obj.empty()) {
        *out += "{}";
        break;
      }
      out->push_back('{');
      if (pretty) out->push_back('\n');
      for (size_t i = 0; i < obj.size(); ++i) {
        if (pretty) AppendIndent(out, (depth + 1) * indent_spaces);
        out->push_back('"');
        *out += EscapeString(obj[i].key);
        *out += pretty ? "\": " : "\":";
        SerializeImpl(obj[i].value, pretty, indent_spaces, depth + 1, out);
        if (i + 1 < obj.size()) out->push_back(',');
        if (pretty) out->push_back('\n');
      }
      if (pretty) AppendIndent(out, depth * indent_spaces);
      out->push_back('}');
      break;
    }
  }
}

}  // namespace

Value::Value() = default;
Value::~Value() = default;
Value::Value(Value&& other) noexcept = default;
Value& Value::operator=(Value&& other) noexcept = default;

Value Value::Null() {
  return Value();
}

Value Value::Bool(bool v) {
  Value out;
  out.type_ = Type::kBool;
  out.bool_val_ = v;
  return out;
}

Value Value::Number(double v) {
  Value out;
  out.type_ = Type::kNumber;
  out.number_val_ = v;
  return out;
}

Value Value::String(std::string v) {
  Value out;
  out.type_ = Type::kString;
  out.string_val_ = std::move(v);
  return out;
}

Value Value::Array() {
  Value out;
  out.type_ = Type::kArray;
  out.array_val_ = std::make_unique<std::vector<Value>>();
  return out;
}

Value Value::Object() {
  Value out;
  out.type_ = Type::kObject;
  out.object_val_ = std::make_unique<std::vector<Member>>();
  return out;
}

bool Value::AsBool(bool fallback) const {
  return type_ == Type::kBool ? bool_val_ : fallback;
}

double Value::AsNumber(double fallback) const {
  return type_ == Type::kNumber ? number_val_ : fallback;
}

const std::string& Value::AsString() const {
  static const std::string kEmpty;
  return type_ == Type::kString ? string_val_ : kEmpty;
}

const std::vector<Value>& Value::AsArray() const {
  static const std::vector<Value> kEmpty;
  return (type_ == Type::kArray && array_val_) ? *array_val_ : kEmpty;
}

const std::vector<Member>& Value::AsObject() const {
  static const std::vector<Member> kEmpty;
  return (type_ == Type::kObject && object_val_) ? *object_val_ : kEmpty;
}

void Value::PushBack(Value v) {
  if (type_ != Type::kArray) {
    type_ = Type::kArray;
    array_val_ = std::make_unique<std::vector<Value>>();
    object_val_.reset();
    string_val_.clear();
  }
  array_val_->push_back(std::move(v));
}

void Value::Set(std::string key, Value v) {
  if (type_ != Type::kObject) {
    type_ = Type::kObject;
    object_val_ = std::make_unique<std::vector<Member>>();
    array_val_.reset();
    string_val_.clear();
  }
  for (auto& member : *object_val_) {
    if (member.key == key) {
      member.value = std::move(v);
      return;
    }
  }
  object_val_->push_back(Member{std::move(key), std::move(v)});
}

const Value* Value::Find(std::string_view key) const {
  if (type_ != Type::kObject || !object_val_) {
    return nullptr;
  }
  for (auto it = object_val_->rbegin(); it != object_val_->rend(); ++it) {
    if (it->key == key) {
      return &it->value;
    }
  }
  return nullptr;
}

bool Value::GetBool(std::string_view key, bool* out) const {
  const Value* v = Find(key);
  if (!v || !v->IsBool()) {
    return false;
  }
  if (out) *out = v->bool_val_;
  return true;
}

bool Value::GetNumber(std::string_view key, double* out) const {
  const Value* v = Find(key);
  if (!v || !v->IsNumber()) {
    return false;
  }
  if (out) *out = v->number_val_;
  return true;
}

bool Value::GetString(std::string_view key, std::string* out) const {
  const Value* v = Find(key);
  if (!v || !v->IsString()) {
    return false;
  }
  if (out) *out = v->string_val_;
  return true;
}

bool Parse(std::string_view input, Value* out) {
  if (!out) {
    return false;
  }
  Parser parser(input);
  Value parsed;
  if (!parser.ParseRoot(&parsed)) {
    return false;
  }
  *out = std::move(parsed);
  return true;
}

std::string EscapeString(std::string_view input) {
  std::string out;
  out.reserve(input.size() + 16);
  for (unsigned char c : input) {
    switch (c) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\b':
        out += "\\b";
        break;
      case '\f':
        out += "\\f";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (c < 0x20u) {
          char hex[8] = {};
          std::snprintf(hex, sizeof(hex), "\\u%04x", static_cast<unsigned>(c));
          out += hex;
        } else {
          out.push_back(static_cast<char>(c));
        }
        break;
    }
  }
  return out;
}

std::string Serialize(const Value& value, bool pretty, int indent_spaces) {
  std::string out;
  out.reserve(128);
  SerializeImpl(value, pretty, indent_spaces, 0, &out);
  return out;
}

}  // namespace lg_json
