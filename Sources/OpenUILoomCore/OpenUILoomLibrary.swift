import Foundation
import OpenUILang

/// Standard OpenUI Lang 1.0 component library definition targeting Telegram Loom.
///
/// Covers 49 components & aliases across Layout, Text & Display, Data & Charts,
/// and Interactive Forms & Actions, fully compatible with `OpenUILang.Library`.
public enum OpenUILoomLibrary {
    /// All supported OpenUI component names in canonical category order.
    public static let supportedComponentNames: [String] = [
        // Layout (12)
        "Stack", "Row", "Col", "Column", "Grid", "Card",
        "Tabs", "TabItem", "Accordion", "AccordionItem", "Divider", "Spacer",
        // Text & Display (12)
        "Text", "TextContent", "Title", "Caption", "Label",
        "Markdown", "Badge", "Tag", "Callout", "Image", "Code", "Quote",
        // Data & Charts (11)
        "Table", "List", "ListItem", "BarChart", "LineChart", "AreaChart",
        "PieChart", "Metric", "Progress", "Sparkline", "Chart",
        // Interactive Forms & Actions (14)
        "Form", "FormControl", "Input", "TextArea", "Select", "SelectItem",
        "Checkbox", "Switch", "Slider", "RadioGroup", "DatePicker",
        "Button", "Buttons", "SegmentedControl",
    ]

    /// Shared immutable `OpenUILang.Library` configured with the full OpenUI-Loom schema.
    public static let standard: Library = {
        do {
            return try Library(json: LangText(specJSON))
        } catch {
            preconditionFailure("OpenUILoomLibrary.specJSON must be valid LibrarySpec JSON: \(error)")
        }
    }()

    /// System prompt for live OpenAI-compatible LLM streaming into `OpenUILoomView`.
    public static let systemPrompt: String = """
    You are an OpenUI Lang 1.0 UI generator for openui-loom (native macOS Loom renderer).
    Output ONLY valid OpenUI Lang 1.0 statements (no prose outside code). Always define `root = ...` first.

    Syntax rules:
    - Statements: `id = Component(arg1, arg2, ...)` and state declarations `$name = defaultValue`.
    - References are hoisted: define `root = Stack([...])` on line 1, then define child statements below it.
    - Actions: `Action([@ToAssistant("msg")])`, `Action([@Set($x, val)])`, `Action([@Reset($x)])`, `Action([@OpenUrl("https://...")])`.
    - Positional arguments only; use `null` to skip optional arguments.

    Key components:
    - Layout: Stack(children, direction?, gap?, padding?), Row(children, gap?, align?), Col(children, gap?), Grid(children, columns?, gap?), Card(title?, children, subtitle?, tone?), Tabs(items, activeIndex?), TabItem(label, children), Accordion(items), AccordionItem(title, children, expanded?), Divider(), Spacer()
    - Text: Text(text, variant?, color?), TextContent(text, size?, color?), Title(text, level?), Markdown(text), Badge(text, color?), Tag(text, color?), Callout(title, body?, tone?), Image(src, alt?, width?, height?), Code(text, language?), Quote(text, author?)
    - Data & Charts: Metric(label, value, delta?, tone?), Progress(value, label?, max?, color?), Table(headers, rows, caption?), List(items), ListItem(title, subtitle?, trailing?, badge?), BarChart(title, labels, series), LineChart(title, labels, series), AreaChart(title, labels, series), PieChart(title, slices), Sparkline(values, color?, label?)
    - Forms & Actions: Form(name, children), FormControl(label, control, hint?), Input(value, placeholder?, type?, name?), TextArea(value, placeholder?, rows?, name?), Select(value, items, placeholder?, name?), SelectItem(value, label), Checkbox(value, label, name?), Switch(value, label, name?), Slider(value, min?, max?, step?, label?, name?), RadioGroup(value, options, label?, name?), DatePicker(value, label?, name?), SegmentedControl(value, options), Button(label, action?, variant?), Buttons(items)
    """

    /// Reusable JSON fragment listing `$ref` objects for all 49 supported components.
    private static let allComponentRefsJSON: String = supportedComponentNames
        .map { "{ \"$ref\": \"#/$defs/\($0)\" }" }
        .joined(separator: ", ")

    /// Full OpenUI Lang 1.0 LibrarySpec JSON consumed by `OpenUILang.Library(json:)`.
    public static let specJSON: String = """
    {
      "id": "openui-loom",
      "version": "1.0.0",
      "root": "Stack",
      "components": {
        "Input": { "signature": "Input(value: $binding<string>, placeholder?: string, type?: string, name?: string)" },
        "TextArea": { "signature": "TextArea(value: $binding<string>, placeholder?: string, rows?: number, name?: string)" },
        "Select": { "signature": "Select(value: $binding<string>, items: SelectItem[], placeholder?: string, name?: string)" },
        "Checkbox": { "signature": "Checkbox(value: $binding<boolean>, label: string, name?: string)" },
        "Switch": { "signature": "Switch(value: $binding<boolean>, label: string, name?: string)" },
        "Slider": { "signature": "Slider(value: $binding<number>, min?: number, max?: number, step?: number, label?: string, name?: string)" },
        "RadioGroup": { "signature": "RadioGroup(value: $binding<string>, options: any[], label?: string, name?: string)" },
        "DatePicker": { "signature": "DatePicker(value: $binding<string>, label?: string, name?: string)" },
        "SegmentedControl": { "signature": "SegmentedControl(value: $binding<number>, options: string[])" },
        "Tabs": { "signature": "Tabs(items: TabItem[], activeIndex?: $binding<number>)" }
      },
      "schema": {
        "properties": {
          "Stack": { "$ref": "#/$defs/Stack" },
          "Row": { "$ref": "#/$defs/Row" },
          "Col": { "$ref": "#/$defs/Col" },
          "Column": { "$ref": "#/$defs/Column" },
          "Grid": { "$ref": "#/$defs/Grid" },
          "Card": { "$ref": "#/$defs/Card" },
          "Tabs": { "$ref": "#/$defs/Tabs" },
          "TabItem": { "$ref": "#/$defs/TabItem" },
          "Accordion": { "$ref": "#/$defs/Accordion" },
          "AccordionItem": { "$ref": "#/$defs/AccordionItem" },
          "Divider": { "$ref": "#/$defs/Divider" },
          "Spacer": { "$ref": "#/$defs/Spacer" },
          "Text": { "$ref": "#/$defs/Text" },
          "TextContent": { "$ref": "#/$defs/TextContent" },
          "Title": { "$ref": "#/$defs/Title" },
          "Caption": { "$ref": "#/$defs/Caption" },
          "Label": { "$ref": "#/$defs/Label" },
          "Markdown": { "$ref": "#/$defs/Markdown" },
          "Badge": { "$ref": "#/$defs/Badge" },
          "Tag": { "$ref": "#/$defs/Tag" },
          "Callout": { "$ref": "#/$defs/Callout" },
          "Image": { "$ref": "#/$defs/Image" },
          "Code": { "$ref": "#/$defs/Code" },
          "Quote": { "$ref": "#/$defs/Quote" },
          "Table": { "$ref": "#/$defs/Table" },
          "List": { "$ref": "#/$defs/List" },
          "ListItem": { "$ref": "#/$defs/ListItem" },
          "BarChart": { "$ref": "#/$defs/BarChart" },
          "LineChart": { "$ref": "#/$defs/LineChart" },
          "AreaChart": { "$ref": "#/$defs/AreaChart" },
          "PieChart": { "$ref": "#/$defs/PieChart" },
          "Metric": { "$ref": "#/$defs/Metric" },
          "Progress": { "$ref": "#/$defs/Progress" },
          "Sparkline": { "$ref": "#/$defs/Sparkline" },
          "Chart": { "$ref": "#/$defs/Chart" },
          "Form": { "$ref": "#/$defs/Form" },
          "FormControl": { "$ref": "#/$defs/FormControl" },
          "Input": { "$ref": "#/$defs/Input" },
          "TextArea": { "$ref": "#/$defs/TextArea" },
          "Select": { "$ref": "#/$defs/Select" },
          "SelectItem": { "$ref": "#/$defs/SelectItem" },
          "Checkbox": { "$ref": "#/$defs/Checkbox" },
          "Switch": { "$ref": "#/$defs/Switch" },
          "Slider": { "$ref": "#/$defs/Slider" },
          "RadioGroup": { "$ref": "#/$defs/RadioGroup" },
          "DatePicker": { "$ref": "#/$defs/DatePicker" },
          "Button": { "$ref": "#/$defs/Button" },
          "Buttons": { "$ref": "#/$defs/Buttons" },
          "SegmentedControl": { "$ref": "#/$defs/SegmentedControl" }
        },
        "$defs": {
          "ActionExpression": { "type": "object" },
          "Stack": {
            "type": "object",
            "properties": {
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "direction": { "type": "string" },
              "gap": { "type": "number" },
              "padding": { "type": "number" },
              "align": { "type": "string" }
            },
            "required": ["children"]
          },
          "Row": {
            "type": "object",
            "properties": {
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "gap": { "type": "number" },
              "align": { "type": "string" },
              "wrap": { "type": "boolean" }
            },
            "required": ["children"]
          },
          "Col": {
            "type": "object",
            "properties": {
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "gap": { "type": "number" },
              "align": { "type": "string" }
            },
            "required": ["children"]
          },
          "Column": {
            "type": "object",
            "properties": {
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "gap": { "type": "number" },
              "align": { "type": "string" }
            },
            "required": ["children"]
          },
          "Grid": {
            "type": "object",
            "properties": {
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "columns": { "type": "number" },
              "gap": { "type": "number" }
            },
            "required": ["children"]
          },
          "Card": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "subtitle": { "type": "string" },
              "tone": { "type": "string" }
            },
            "required": []
          },
          "Tabs": {
            "type": "object",
            "properties": {
              "items": { "type": "array", "items": { "$ref": "#/$defs/TabItem" } },
              "activeIndex": { "type": "number" }
            },
            "required": ["items"]
          },
          "TabItem": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } }
            },
            "required": ["label", "children"]
          },
          "Accordion": {
            "type": "object",
            "properties": {
              "items": { "type": "array", "items": { "$ref": "#/$defs/AccordionItem" } }
            },
            "required": ["items"]
          },
          "AccordionItem": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } },
              "expanded": { "type": "boolean" }
            },
            "required": ["title", "children"]
          },
          "Divider": {
            "type": "object",
            "properties": {
              "label": { "type": "string" }
            },
            "required": []
          },
          "Spacer": {
            "type": "object",
            "properties": {
              "size": { "type": "number" }
            },
            "required": []
          },
          "Text": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "variant": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "TextContent": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "size": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Title": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "level": { "type": "number" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Caption": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Label": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Markdown": {
            "type": "object",
            "properties": {
              "text": { "type": "string" }
            },
            "required": ["text"]
          },
          "Badge": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Tag": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "color": { "type": "string" }
            },
            "required": ["text"]
          },
          "Callout": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "body": { "type": "string" },
              "tone": { "type": "string" }
            },
            "required": ["title"]
          },
          "Image": {
            "type": "object",
            "properties": {
              "src": { "type": "string" },
              "alt": { "type": "string" },
              "width": { "type": "number" },
              "height": { "type": "number" }
            },
            "required": ["src"]
          },
          "Code": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "language": { "type": "string" }
            },
            "required": ["text"]
          },
          "Quote": {
            "type": "object",
            "properties": {
              "text": { "type": "string" },
              "author": { "type": "string" }
            },
            "required": ["text"]
          },
          "Table": {
            "type": "object",
            "properties": {
              "headers": { "type": "array", "items": { "type": "string" } },
              "rows": { "type": "array", "items": { "anyOf": [{ "type": "array" }, { "type": "string" }, { "type": "number" }] } },
              "caption": { "type": "string" }
            },
            "required": ["headers"]
          },
          "List": {
            "type": "object",
            "properties": {
              "items": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON), { "type": "string" }, { "type": "number" }, { "type": "object" }] } },
              "ordered": { "type": "boolean" }
            },
            "required": ["items"]
          },
          "ListItem": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "subtitle": { "type": "string" },
              "trailing": { "type": "string" },
              "badge": { "type": "string" }
            },
            "required": ["title"]
          },
          "BarChart": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "labels": { "type": "array", "items": { "anyOf": [{ "type": "string" }, { "type": "number" }] } },
              "series": { "type": "array", "items": { "type": "object" } },
              "stacked": { "type": "boolean" }
            },
            "required": ["title"]
          },
          "LineChart": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "labels": { "type": "array", "items": { "anyOf": [{ "type": "string" }, { "type": "number" }] } },
              "series": { "type": "array", "items": { "type": "object" } },
              "showPreview": { "type": "boolean" }
            },
            "required": ["title"]
          },
          "AreaChart": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "labels": { "type": "array", "items": { "anyOf": [{ "type": "string" }, { "type": "number" }] } },
              "series": { "type": "array", "items": { "type": "object" } },
              "stacked": { "type": "boolean" }
            },
            "required": ["title"]
          },
          "PieChart": {
            "type": "object",
            "properties": {
              "title": { "type": "string" },
              "slices": { "type": "array", "items": { "anyOf": [{ "type": "object" }, { "type": "number" }] } },
              "centerText": { "type": "string" }
            },
            "required": ["title"]
          },
          "Metric": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "value": { "type": "string" },
              "delta": { "type": "string" },
              "tone": { "type": "string" }
            },
            "required": ["label", "value"]
          },
          "Progress": {
            "type": "object",
            "properties": {
              "value": { "type": "number" },
              "label": { "type": "string" },
              "max": { "type": "number" },
              "color": { "type": "string" }
            },
            "required": ["value"]
          },
          "Sparkline": {
            "type": "object",
            "properties": {
              "values": { "type": "array", "items": { "anyOf": [{ "type": "number" }, { "type": "null" }] } },
              "color": { "type": "string" },
              "label": { "type": "string" }
            },
            "required": ["values"]
          },
          "Chart": {
            "type": "object",
            "properties": {
              "kind": { "type": "string" },
              "title": { "type": "string" },
              "labels": { "type": "array", "items": { "anyOf": [{ "type": "string" }, { "type": "number" }] } },
              "series": { "type": "array", "items": { "type": "object" } }
            },
            "required": ["kind"]
          },
          "Form": {
            "type": "object",
            "properties": {
              "name": { "type": "string" },
              "children": { "type": "array", "items": { "anyOf": [\(allComponentRefsJSON)] } }
            },
            "required": ["name", "children"]
          },
          "FormControl": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "control": {
                "anyOf": [
                  { "$ref": "#/$defs/Input" },
                  { "$ref": "#/$defs/TextArea" },
                  { "$ref": "#/$defs/Select" },
                  { "$ref": "#/$defs/Checkbox" },
                  { "$ref": "#/$defs/Switch" },
                  { "$ref": "#/$defs/Slider" },
                  { "$ref": "#/$defs/RadioGroup" },
                  { "$ref": "#/$defs/DatePicker" },
                  { "$ref": "#/$defs/SegmentedControl" }
                ]
              },
              "hint": { "type": "string" },
              "required": { "type": "boolean" }
            },
            "required": ["label", "control"]
          },
          "Input": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "placeholder": { "type": "string" },
              "type": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "TextArea": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "placeholder": { "type": "string" },
              "rows": { "type": "number" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "Select": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "items": { "type": "array", "items": { "anyOf": [{ "$ref": "#/$defs/SelectItem" }, { "type": "object" }, { "type": "string" }] } },
              "placeholder": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "SelectItem": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "label": { "type": "string" }
            },
            "required": ["value", "label"]
          },
          "Checkbox": {
            "type": "object",
            "properties": {
              "value": { "type": "boolean", "default": false },
              "label": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": ["value", "label"]
          },
          "Switch": {
            "type": "object",
            "properties": {
              "value": { "type": "boolean", "default": false },
              "label": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": ["value", "label"]
          },
          "Slider": {
            "type": "object",
            "properties": {
              "value": { "type": "number" },
              "min": { "type": "number" },
              "max": { "type": "number" },
              "step": { "type": "number" },
              "label": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "RadioGroup": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "options": { "type": "array", "items": { "anyOf": [{ "type": "object" }, { "type": "string" }] } },
              "label": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "DatePicker": {
            "type": "object",
            "properties": {
              "value": { "type": "string" },
              "label": { "type": "string" },
              "name": { "type": "string" }
            },
            "required": []
          },
          "Button": {
            "type": "object",
            "properties": {
              "label": { "type": "string" },
              "action": { "$ref": "#/$defs/ActionExpression" },
              "variant": { "type": "string" }
            },
            "required": ["label"]
          },
          "Buttons": {
            "type": "object",
            "properties": {
              "items": { "type": "array", "items": { "$ref": "#/$defs/Button" } }
            },
            "required": ["items"]
          },
          "SegmentedControl": {
            "type": "object",
            "properties": {
              "value": { "type": "number", "default": 0 },
              "options": { "type": "array", "items": { "type": "string" } }
            },
            "required": ["value", "options"]
          }
        }
      }
    }
    """
}
