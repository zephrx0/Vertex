package vlesscore

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"strings"

	"gopkg.in/yaml.v3"
)

// YamlToJson разбирает YAML 1.2 (включая Clash/Mihomo flow-маппинги - {name: ..., server: ...},
// якоря <<, кавычки с двоеточиями, IPv6 и вложенные списки) через gopkg.in/yaml.v3
// и возвращает JSON-строку (либо "", если вход не является YAML-объектом/массивом).
func YamlToJson(yamlText string) string {
	trimmed := strings.TrimSpace(yamlText)
	if trimmed == "" {
		return ""
	}
	dec := yaml.NewDecoder(strings.NewReader(trimmed))
	var docs []interface{}
	for {
		var node interface{}
		err := dec.Decode(&node)
		if err == io.EOF {
			break
		}
		if err != nil {
			return ""
		}
		if node == nil {
			continue
		}
		norm := normalizeYAML(node)
		switch norm.(type) {
		case map[string]interface{}, []interface{}:
			docs = append(docs, norm)
		default:
			return ""
		}
	}
	if len(docs) == 0 {
		return ""
	}
	var target interface{} = docs[0]
	if len(docs) > 1 {
		target = docs
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(target); err != nil {
		return ""
	}
	return strings.TrimSpace(buf.String())
}

func normalizeYAML(v interface{}) interface{} {
	switch val := v.(type) {
	case map[string]interface{}:
		out := make(map[string]interface{}, len(val))
		for k, item := range val {
			out[k] = normalizeYAML(item)
		}
		return out
	case map[interface{}]interface{}:
		out := make(map[string]interface{}, len(val))
		for k, item := range val {
			out[fmt.Sprint(k)] = normalizeYAML(item)
		}
		return out
	case []interface{}:
		out := make([]interface{}, len(val))
		for i, item := range val {
			out[i] = normalizeYAML(item)
		}
		return out
	default:
		return val
	}
}
