// See glib.h. MIT License, like the rest of FramIQ.
#include "glib.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cwctype>
#include <dirent.h>
#include <expat.h>
#include <fnmatch.h>
#include <fstream>
#include <iterator>
#include <string>
#include <sys/stat.h>
#include <vector>

// Memory
void *g_malloc(gsize size) { return g_realloc(nullptr, size); }
void *g_realloc(void *memory, gsize size) {
    if (size == 0) { free(memory); return nullptr; }
    void *result = realloc(memory, size);
    if (!result) abort();
    return result;
}
void g_free(void *memory) { free(memory); }
static gchar *copied(const std::string &text) {
    auto result = (gchar *)g_malloc(text.size() + 1);
    memcpy(result, text.c_str(), text.size() + 1);
    return result;
}
gchar *g_strdup(const gchar *text) { return text ? copied(text) : nullptr; }

// Arrays
GPtrArray *g_ptr_array_new() { return (GPtrArray *)calloc(1, sizeof(GPtrArray)); }
gpointer *g_ptr_array_free(GPtrArray *array, gboolean everything) {
    gpointer *items = array->pdata;
    free(array);
    if (!everything) return items;
    free(items);
    return nullptr;
}
void g_ptr_array_set_size(GPtrArray *array, gint length) {
    const guint wanted = (guint)length;
    if (wanted > array->capacity) {
        array->capacity = wanted * 2 < 16 ? 16 : wanted * 2;
        array->pdata = (gpointer *)g_realloc(array->pdata, array->capacity * sizeof(gpointer));
    }
    for (guint i = array->len; i < wanted; i++) array->pdata[i] = nullptr;
    array->len = wanted;
}
void g_ptr_array_add(GPtrArray *array, gpointer item) {
    g_ptr_array_set_size(array, (gint)array->len + 1);
    array->pdata[array->len - 1] = item;
}
gpointer g_ptr_array_remove_index_fast(GPtrArray *array, guint index) {
    g_assert(index < array->len);
    gpointer item = array->pdata[index];
    array->pdata[index] = array->pdata[--array->len];
    return item;
}
void g_ptr_array_remove_range(GPtrArray *array, guint index, guint count) {
    g_assert(index <= array->len && count <= array->len - index);
    if (count == 0) return;
    memmove(array->pdata + index, array->pdata + index + count, (array->len - index - count) * sizeof(gpointer));
    array->len -= count;
}

// Text
struct GString { std::string text; };
GString *g_string_sized_new(gsize size) { auto s = new GString; s->text.reserve(size); return s; }
GString *g_string_append(GString *text, const gchar *more) { text->text += more; return text; }
gchar *g_string_free(GString *text, gboolean everything) {
    gchar *result = everything ? nullptr : copied(text->text);
    delete text;
    return result;
}
/// Length of the character at `text`; broken UTF-8 counts byte by byte and never runs past the end.
static int width(const gchar *text) {
    const auto c = (unsigned char)*text;
    const int wanted = c < 0xC0 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : c < 0xF8 ? 4 : 1;
    for (int i = 1; i < wanted; i++) if (((unsigned char)text[i] & 0xC0) != 0x80) return 1;
    return wanted;
}
gunichar g_utf8_get_char(const gchar *text) {
    const int n = width(text);
    const auto c = (unsigned char)*text;
    if (n == 1) return c;
    gunichar result = c & (0x7F >> n);
    for (int i = 1; i < n; i++) result = result << 6 | ((unsigned char)text[i] & 0x3F);
    return result;
}
const gchar *g_utf8_next_char(const gchar *text) { return text + width(text); }
gboolean g_unichar_isspace(gunichar c) { return c == ' ' || (c >= 9 && c <= 13) || c == 0xA0 || c == 0x3000 || (c >= 0x2000 && c <= 0x200A); }
gunichar g_unichar_tolower(gunichar c) {
    if (c < 128) return c >= 'A' && c <= 'Z' ? c + 32 : c;
    // Latin letters with accents; independent of the locale.
    if ((c >= 0xC0 && c <= 0xDE && c != 0xD7)) return c + 32;
    return c;
}
static void append(std::string &text, gunichar c) {
    if (c < 0x80) text += (char)c;
    else if (c < 0x800) { text += (char)(0xC0 | c >> 6); text += (char)(0x80 | (c & 0x3F)); }
    else if (c < 0x10000) { text += (char)(0xE0 | c >> 12); text += (char)(0x80 | (c >> 6 & 0x3F)); text += (char)(0x80 | (c & 0x3F)); }
    else { text += (char)(0xF0 | c >> 18); text += (char)(0x80 | (c >> 12 & 0x3F)); text += (char)(0x80 | (c >> 6 & 0x3F)); text += (char)(0x80 | (c & 0x3F)); }
}
gchar *g_utf8_casefold(const gchar *text, ptrdiff_t length) {
    const std::string source = length < 0 ? std::string(text) : std::string(text, (size_t)length);
    std::string result;
    for (const gchar *p = source.c_str(); *p; p = g_utf8_next_char(p)) append(result, g_unichar_tolower(g_utf8_get_char(p)));
    return copied(result);
}
gboolean g_str_has_prefix(const gchar *text, const gchar *prefix) { return strncmp(text, prefix, strlen(prefix)) == 0; }

static std::string formatted(const gchar *format, va_list arguments) {
    gchar *text = nullptr;
    if (vasprintf(&text, format, arguments) < 0) return "";
    std::string result = text;
    free(text);
    return result;
}
/// Only saving a database needs this, which FramIQ never does. The arguments are not escaped one by one.
gchar *g_markup_vprintf_escaped(const gchar *format, va_list arguments) { return copied(formatted(format, arguments)); }

// Files
struct GDir { DIR *directory; };
struct GPatternSpec { std::string pattern; };
gchar *g_build_filename(const gchar *first, ...) {
    std::string path = first;
    va_list arguments;
    va_start(arguments, first);
    while (auto part = va_arg(arguments, const gchar *)) {
        if (path.empty() || path.back() != '/') path += '/';
        path += part;
    }
    va_end(arguments);
    return copied(path);
}
const gchar *g_get_user_data_dir() { return "/nonexistent"; }
gboolean g_file_test(const gchar *path, int) { struct stat info; return stat(path, &info) == 0 && S_ISDIR(info.st_mode); }
GDir *g_dir_open(const gchar *path, guint, GError **) { DIR *d = opendir(path); return d ? new GDir{d} : nullptr; }
const gchar *g_dir_read_name(GDir *directory) {
    while (auto entry = readdir(directory->directory))
        if (strcmp(entry->d_name, ".") && strcmp(entry->d_name, "..")) return entry->d_name;
    return nullptr;
}
void g_dir_close(GDir *directory) { closedir(directory->directory); delete directory; }
GPatternSpec *g_pattern_spec_new(const gchar *pattern) { return new GPatternSpec{pattern}; }
gboolean g_pattern_match(GPatternSpec *pattern, guint, const gchar *text, const gchar *) { return fnmatch(pattern->pattern.c_str(), text, 0) == 0; }
void g_pattern_spec_free(GPatternSpec *pattern) { delete pattern; }

// Errors
static void fail(GError **error, int code, const std::string &message) {
    if (!error || *error) return;
    *error = (GError *)g_malloc(sizeof(GError));
    (*error)->code = code;
    (*error)->message = copied(message);
}
void g_set_error(GError **error, int, int code, const gchar *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    fail(error, code, formatted(format, arguments));
    va_end(arguments);
}
void g_warning(const gchar *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    fprintf(stderr, "%s\n", formatted(format, arguments).c_str());
    va_end(arguments);
}
gboolean g_file_get_contents(const gchar *path, gchar **contents, gsize *length, GError **error) {
    std::ifstream file(path, std::ios::binary);
    if (!file) { fail(error, G_FILE_ERROR_NOENT, "cannot be opened"); return FALSE; }
    const std::string text((std::istreambuf_iterator<char>(file)), {});
    *contents = copied(text);
    *length = text.size();
    return TRUE;
}

// XML
struct GMarkupParseContext {
    const GMarkupParser *parser;
    gpointer data;
    XML_Parser expat;
    std::vector<std::string> elements;
    std::string text;
    GError *error = nullptr;

    /// Expat delivers text in pieces, GLib as a whole.
    void flush() {
        if (!text.empty() && !elements.empty() && !error && parser->text) parser->text(this, text.c_str(), text.size(), data, &error);
        text.clear();
        stopIfNeeded();
    }
    void stopIfNeeded() { if (error) XML_StopParser(expat, XML_FALSE); }
};
static void XMLCALL started(void *user, const XML_Char *name, const XML_Char **attributes) {
    auto c = (GMarkupParseContext *)user;
    c->flush();
    if (c->error) return;
    c->elements.push_back(name);
    std::vector<const gchar *> names, values;
    for (int i = 0; attributes[i]; i += 2) { names.push_back(attributes[i]); values.push_back(attributes[i + 1]); }
    names.push_back(nullptr);
    values.push_back(nullptr);
    c->parser->start_element(c, name, names.data(), values.data(), c->data, &c->error);
    c->stopIfNeeded();
}
static void XMLCALL ended(void *user, const XML_Char *name) {
    auto c = (GMarkupParseContext *)user;
    c->flush();
    if (c->error) return;
    c->parser->end_element(c, name, c->data, &c->error);
    c->elements.pop_back();
    c->stopIfNeeded();
}
static void XMLCALL wrote(void *user, const XML_Char *text, int length) { ((GMarkupParseContext *)user)->text.append(text, (size_t)length); }

GMarkupParseContext *g_markup_parse_context_new(const GMarkupParser *parser, GMarkupParseFlags, gpointer data, GDestroyNotify) {
    auto context = new GMarkupParseContext{parser, data, XML_ParserCreate("UTF-8"), {}, {}, nullptr};
    XML_SetUserData(context->expat, context);
    XML_SetElementHandler(context->expat, started, ended);
    XML_SetCharacterDataHandler(context->expat, wrote);
    return context;
}
gboolean g_markup_parse_context_parse(GMarkupParseContext *context, const gchar *text, gsize length, GError **error) {
    const auto status = XML_Parse(context->expat, text, (int)length, XML_TRUE);
    if (context->error) { if (error) *error = context->error; return FALSE; }
    if (status == XML_STATUS_ERROR) { fail(error, G_MARKUP_ERROR_PARSE, XML_ErrorString(XML_GetErrorCode(context->expat))); return FALSE; }
    return TRUE;
}
const gchar *g_markup_parse_context_get_element(GMarkupParseContext *context) { return context->elements.empty() ? "" : context->elements.back().c_str(); }
void g_markup_parse_context_get_position(GMarkupParseContext *context, gint *line, gint *column) {
    *line = (gint)XML_GetCurrentLineNumber(context->expat);
    *column = (gint)XML_GetCurrentColumnNumber(context->expat) + 1;
}
void g_markup_parse_context_free(GMarkupParseContext *context) { XML_ParserFree(context->expat); delete context; }
