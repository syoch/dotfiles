## TL;DR

Luminary v2.1.1 の `LDAP_ACCOUNT_ADDITIONAL_ATTRIBUTES` は `attr:label:default:type` のコロン区切り形式のみを実装しており、ドキュメント記載の JSON 形式はこのバージョンでは使えない。

## 根拠

- `ldap_complete_attribute_array()` は `split_escaped($additional_attributes, ',')` → `split_escaped($this_attr, ':')` で解析し、`json_decode` を持たない。
- 属性名の `+` サフィックスで複数値 (`multipleinput`)、`^` でバイナリ、第 4 引数で `textarea` 等の入力種別を指定できる。
- 属性名は `strtolower()` されるため、PHP の `ldap_get_entries()` が返す小文字キーと一致する。
- `sshpublickey` は標準のユーザー編集可能属性に含まれるため、セルフサービス画面では追加設定なしで表示される。
