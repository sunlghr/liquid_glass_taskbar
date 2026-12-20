#ifndef RUNNER_JSON_VALUE_H_
#define RUNNER_JSON_VALUE_H_

#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace lg_json {

struct Member;

// Lightweight, exception-free RFC 8259 JSON value, parser, and serializer.
// Built for MSVC /W4 /WX with _HAS_EXCEPTIONS=0.
class Value {
 public:
  enum class Type {
    kNull,
    kBool,
    kNumber,
    kString,
    kArray,
    kObject,
  };

  Value();
  ~Value();

  Value(Value&& other) noexcept;
  Value& operator=(Value&& other) noexcept;
  Value(const Value&) = delete;
  Value& operator=(const Value&) = delete;

  static Value Null();
  static Value Bool(bool v);
  static Value Number(double v);
  static Value String(std::string v);
  static Value Array();
  static Value Object();

  Type type() const { return type_; }
  bool IsNull() const { return type_ == Type::kNull; }
  bool IsBool() const { return type_ == Type::kBool; }
  bool IsNumber() const { return type_ == Type::kNumber; }
  bool IsString() const { return type_ == Type::kString; }
  bool IsArray() const { return type_ == Type::kArray; }
  bool IsObject() const { return type_ == Type::kObject; }

  bool AsBool(bool fallback = false) const;
  double AsNumber(double fallback = 0.0) const;
  const std::string& AsString() const;
  const std::vector<Value>& AsArray() const;
  const std::vector<Member>& AsObject() const;

  void PushBack(Value v);
  void Set(std::string key, Value v);

  // Looks up a direct child member by key (last-key-wins if duplicated).
  const Value* Find(std::string_view key) const;

  // Typed direct-child lookups; return true only when key exists with the
  // expected JSON value type.
  bool GetBool(std::string_view key, bool* out) const;
  bool GetNumber(std::string_view key, double* out) const;
  bool GetString(std::string_view key, std::string* out) const;

 private:
  Type type_ = Type::kNull;
  bool bool_val_ = false;
  double number_val_ = 0.0;
  std::string string_val_;
  std::unique_ptr<std::vector<Value>> array_val_;
  std::unique_ptr<std::vector<Member>> object_val_;
};

struct Member {
  std::string key;
  Value value;
};

// Strictly parses an RFC 8259 JSON document (UTF-8, optional leading BOM).
// Returns false without modifying |out| on syntax error or excessive nesting.
bool Parse(std::string_view input, Value* out);

// Escapes a UTF-8 string for inclusion inside JSON double quotes.
std::string EscapeString(std::string_view input);

// Serializes a JSON value back to UTF-8 JSON text.
std::string Serialize(const Value& value,
                      bool pretty = false,
                      int indent_spaces = 2);

}  // namespace lg_json

#endif  // RUNNER_JSON_VALUE_H_
