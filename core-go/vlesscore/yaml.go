package vlesscore

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"strings"

	"gopkg.in/yaml.v3"
)

const (
	maxYAMLBytes = 2 * 1024 * 1024
	maxYAMLDepth = 32
	maxYAMLNodes = 50000
)

// YamlToJson разбирает YAML 1.2 (включая Clash/Mihomo flow-маппинги - {name: ..., server: ...},
// якоря <<, кавычки с двоеточиями, IPv6 и вложенные списки) через gopkg.in/yaml.v3
// и возвращает JSON-строку (либо "", если вход не является YAML-объектом/массивом).
func YamlToJson(yamlText string) string {
	if len(yamlText) > maxYAMLBytes {
		return ""
	}
	trimmed := strings.TrimSpace(yamlText)
	if trimmed == "" {
		return ""
	}
	dec := yaml.NewDecoder(strings.NewReader(trimmed))
	var docs []interface{}
	nodes := 0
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
		norm, err := normalizeYAML(node, 0, &nodes)
		if err != nil {
			return ""
		}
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

func normalizeYAML(v interface{}, depth int, nodes *int) (interface{}, error) {
	(*nodes)++
	if depth > maxYAMLDepth || *nodes > maxYAMLNodes {
		return nil, fmt.Errorf("YAML structure exceeds limits")
	}
	switch val := v.(type) {
	case map[string]interface{}:
		out := make(map[string]interface{}, len(val))
		for k, item := range val {
			child, err := normalizeYAML(item, depth+1, nodes)
			if err != nil {
				return nil, err
			}
			out[k] = child
		}
		return out, nil
	case map[interface{}]interface{}:
		out := make(map[string]interface{}, len(val))
		for k, item := range val {
			child, err := normalizeYAML(item, depth+1, nodes)
			if err != nil {
				return nil, err
			}
			out[fmt.Sprint(k)] = child
		}
		return out, nil
	case []interface{}:
		out := make([]interface{}, len(val))
		for i, item := range val {
			child, err := normalizeYAML(item, depth+1, nodes)
			if err != nil {
				return nil, err
			}
			out[i] = child
		}
		return out, nil
	default:
		return val, nil
	}
}
