// The few GLib functions Lensfun uses, written for FramIQ on top of the C++ library and Expat, which macOS includes.
// Saves shipping GLib. Contains no GLib code. MIT License, like the rest of FramIQ.
#ifndef FRAMIQ_GLIB_H
#define FRAMIQ_GLIB_H

#include <cfloat>
#include <climits>
#include <cstdarg>
#include <cstddef>
#include <cstdint>
#include <mutex>

typedef char gchar;
typedef int gint;
typedef int gboolean;
typedef unsigned int guint;
typedef size_t gsize;
typedef unsigned char guchar;
typedef uint32_t guint32;
typedef uint64_t guint64;
typedef uint32_t gunichar;
typedef void *gpointer;
typedef const void *gconstpointer;
typedef gint (*GCompareFunc)(gconstpointer, gconstpointer);
typedef void (*GDestroyNotify)(gpointer);
#ifndef TRUE
#define TRUE 1
#define FALSE 0
#endif

// Memory
void *g_malloc(gsize size);
void *g_realloc(void *memory, gsize size);
void g_free(void *memory);
gchar *g_strdup(const gchar *text);
#define g_new(type, count) ((type *)g_malloc(sizeof(type) * (count)))

// Arrays
struct GPtrArray { gpointer *pdata; guint len; guint capacity; };
GPtrArray *g_ptr_array_new();
gpointer *g_ptr_array_free(GPtrArray *array, gboolean everything);
void g_ptr_array_add(GPtrArray *array, gpointer item);
void g_ptr_array_set_size(GPtrArray *array, gint length);
gpointer g_ptr_array_remove_index_fast(GPtrArray *array, guint index);
void g_ptr_array_remove_range(GPtrArray *array, guint index, guint count);
#define g_ptr_array_index(array, index) ((array)->pdata[index])

// Text
struct GString;
GString *g_string_sized_new(gsize size);
GString *g_string_append(GString *text, const gchar *more);
gchar *g_string_free(GString *text, gboolean everything);
gunichar g_utf8_get_char(const gchar *text);
const gchar *g_utf8_next_char(const gchar *text);
gboolean g_unichar_isspace(gunichar c);
gunichar g_unichar_tolower(gunichar c);
gchar *g_utf8_casefold(const gchar *text, ptrdiff_t length);
gboolean g_str_has_prefix(const gchar *text, const gchar *prefix);
gchar *g_markup_vprintf_escaped(const gchar *format, va_list arguments);

// Locks
#define GLIB_CHECK_VERSION(major, minor, micro) 1
struct GMutex { std::mutex lock; };
inline void g_mutex_lock(GMutex *mutex) { mutex->lock.lock(); }
inline void g_mutex_unlock(GMutex *mutex) { mutex->lock.unlock(); }

// Files
struct GDir;
struct GPatternSpec;
enum { G_FILE_TEST_IS_DIR = 4 };
enum { G_FILE_ERROR_ACCES = 2, G_FILE_ERROR_NOENT = 4 };
gchar *g_build_filename(const gchar *first, ...);
const gchar *g_get_user_data_dir();
gboolean g_file_test(const gchar *path, int test);
GDir *g_dir_open(const gchar *path, guint flags, struct GError **error);
const gchar *g_dir_read_name(GDir *directory);
void g_dir_close(GDir *directory);
GPatternSpec *g_pattern_spec_new(const gchar *pattern);
gboolean g_pattern_match(GPatternSpec *pattern, guint length, const gchar *text, const gchar *reversed);
void g_pattern_spec_free(GPatternSpec *pattern);

// Errors
struct GError { int code; gchar *message; };
gboolean g_file_get_contents(const gchar *path, gchar **contents, gsize *length, GError **error);
void g_set_error(GError **error, int domain, int code, const gchar *format, ...);
void g_warning(const gchar *format, ...);
#define g_assert(condition) do { if (!(condition)) __builtin_trap(); } while (0)

// XML
enum { G_MARKUP_ERROR = 1 };
enum { G_MARKUP_ERROR_PARSE = 2, G_MARKUP_ERROR_UNKNOWN_ATTRIBUTE = 4, G_MARKUP_ERROR_INVALID_CONTENT = 5 };
enum GMarkupParseFlags { G_MARKUP_DEFAULT_FLAGS = 0 };
struct GMarkupParseContext;
struct GMarkupParser {
    void (*start_element)(GMarkupParseContext *, const gchar *, const gchar **, const gchar **, gpointer, GError **);
    void (*end_element)(GMarkupParseContext *, const gchar *, gpointer, GError **);
    void (*text)(GMarkupParseContext *, const gchar *, gsize, gpointer, GError **);
    void (*passthrough)(GMarkupParseContext *, const gchar *, gsize, gpointer, GError **);
    void (*error)(GMarkupParseContext *, GError *, gpointer);
};
GMarkupParseContext *g_markup_parse_context_new(const GMarkupParser *parser, GMarkupParseFlags flags, gpointer data, GDestroyNotify destroy);
gboolean g_markup_parse_context_parse(GMarkupParseContext *context, const gchar *text, gsize length, GError **error);
const gchar *g_markup_parse_context_get_element(GMarkupParseContext *context);
void g_markup_parse_context_get_position(GMarkupParseContext *context, gint *line, gint *column);
void g_markup_parse_context_free(GMarkupParseContext *context);

#endif
