<?php
// FramIQ shows client galleries on this web server. FramIQ on the Mac fills it and can replace this file.
// Only requests signed on that Mac may change anything. This file contains just the public half of the key.
declare(strict_types=1);

const FRAMIQ = 1;
const KEY = '%KEY%';
/// Folder next to this file. Everything in it starts with GUARD, so a direct request never shows anything, whatever the server allows.
const STORE = '%STORE%';
const GUARD = '<?php exit; __halt_compiler();';
const ALLOWED_FAILURES = 5;
const SESSION = 43200;

// Some hosts switch off single functions, which then do not exist at all.
if (function_exists('ini_set')) ini_set('display_errors', '0');
// Several requests of one visitor at the same time are normal, a slow one should still end.
if (function_exists('set_time_limit')) set_time_limit(120);
umask(0077);
while (ob_get_level() > 0) ob_end_clean();
header("Content-Security-Policy: default-src 'none'; img-src 'self'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'");
header('X-Content-Type-Options: nosniff');
header('Referrer-Policy: no-referrer');
header('X-Robots-Tag: noindex, nofollow');
header('Cross-Origin-Resource-Policy: same-origin');
header('Cache-Control: no-store');
header_remove('X-Powered-By');

function finish(int $status) { http_response_code($status); exit; }
function answer(array $value, int $status = 200) {
    http_response_code($status);
    header('Content-Type: application/json');
    echo json_encode($value, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    exit;
}
function parameter(string $name): string { return isset($_GET[$name]) && is_string($_GET[$name]) ? $_GET[$name] : ''; }

$page = parameter('p');
$isPost = ($_SERVER['REQUEST_METHOD'] ?? 'GET') === 'POST';
// A proxy in front of the server may take care of HTTPS.
$isSecure = (!empty($_SERVER['HTTPS']) && strtolower($_SERVER['HTTPS']) !== 'off') || strtolower($_SERVER['HTTP_X_FORWARDED_PROTO'] ?? '') === 'https';
$isLocal = in_array($_SERVER['REMOTE_ADDR'] ?? '', ['127.0.0.1', '::1'], true) && preg_match('/^(localhost|127\.0\.0\.1)(:\d+)?$/', $_SERVER['HTTP_HOST'] ?? '');

if ($page === 'hello') {
    $needed = ['sodium_crypto_sign_verify_detached', 'flock', 'random_bytes', 'password_hash', 'file_put_contents', 'rename', 'unlink', 'mkdir', 'fpassthru'];
    answer(['framiq' => FRAMIQ, 'time' => time(), 'php' => PHP_VERSION, 'isSupported' => PHP_VERSION_ID >= 80100, 'missing' => array_values(array_filter($needed, function ($name) { return !function_exists($name); }))]);
}
if (PHP_VERSION_ID < 80100) finish(503);
if (!$isSecure && !$isLocal) {
    if ($isPost) finish(403);
    header('Location: https://' . ($_SERVER['HTTP_HOST'] ?? '') . ($_SERVER['REQUEST_URI'] ?? '/'));
    finish(308);
}

// MARK: Files

function folder(string $name = ''): string { return __DIR__ . '/' . STORE . ($name === '' ? '' : '/' . $name); }

function prepare_store(): bool {
    if (!is_dir(folder()) && !@mkdir(folder(), 0700)) return false;
    // Three more ways to keep the folder closed, for servers that do not run PHP in it.
    if (!is_file(folder('.htaccess'))) @file_put_contents(folder('.htaccess'), "<IfModule mod_authz_core.c>\nRequire all denied\n</IfModule>\n<IfModule !mod_authz_core.c>\nDeny from all\n</IfModule>\n");
    if (!is_file(folder('index.html'))) @file_put_contents(folder('index.html'), '');
    return is_writable(folder());
}

function read_json(string $file): ?array {
    $text = @file_get_contents($file);
    if ($text === false) return null;
    $value = json_decode(substr($text, strlen(GUARD)), true);
    return is_array($value) ? $value : null;
}

/// Like `read_json`, but a file that is there and cannot be read is not mistaken for an empty one. Otherwise choices of clients could be overwritten.
function read_state(string $file): array {
    $value = read_json($file);
    clearstatcache();
    if ($value === null && file_exists($file)) finish(503);
    return $value ?? [];
}

/// Replaces the file in one step, so nobody reads half of it.
function write_json(string $file, array $value): void {
    $new = $file . '.' . bin2hex(random_bytes(6)) . '.php';
    $text = GUARD . json_encode($value, JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    if (@file_put_contents($new, $text) !== strlen($text) || !@rename($new, $file)) { @unlink($new); finish(507); }
}

/// Changes a file while everyone else waits. Whatever `$change` returns is passed on.
function change(string $folder, string $name, callable $change) {
    $lock = @fopen("$folder/$name.lock.php", 'c');
    if (!$lock || !flock($lock, LOCK_EX)) finish(503);
    $file = "$folder/$name.php";
    $value = read_state($file);
    $before = $value;
    $result = $change($value);
    if ($value !== $before) write_json($file, $value);
    flock($lock, LOCK_UN);
    fclose($lock);
    return $result;
}

/// Parts of uploads that were never finished.
function remove_parts(string $folder, string $name): void {
    foreach (@scandir($folder) ?: [] as $file) if (strncmp($file, "$name.", strlen($name) + 1) === 0 && substr($file, -9) === '.part.php') @unlink("$folder/$file");
}

function remove_folder(string $folder): void {
    foreach (@scandir($folder) ?: [] as $name) if ($name !== '.' && $name !== '..') @unlink("$folder/$name");
    @rmdir($folder);
}

/// Pictures begin with GUARD and their checksum.
function picture_start(): int { return strlen(GUARD) + 65; }
function checksum(string $file): string {
    $text = @file_get_contents($file, false, null, strlen(GUARD), 64);
    return $text === false ? '' : $text;
}
function send_file(string $file, string $type, string $cache = 'no-store'): void {
    $handle = @fopen($file, 'rb');
    if (!$handle) finish(404);
    header('Content-Type: ' . $type);
    header('Content-Length: ' . (filesize($file) - picture_start()));
    header('Cache-Control: ' . $cache);
    fseek($handle, picture_start());
    fpassthru($handle);
    exit;
}

// MARK: The Mac

if (strncmp($page, 'owner-', 6) === 0) {
    if (!$isPost) finish(405);
    if (!function_exists('sodium_crypto_sign_verify_detached')) finish(503);
    $time = $_SERVER['HTTP_X_FRAMIQ_TIME'] ?? ''; $nonce = $_SERVER['HTTP_X_FRAMIQ_NONCE'] ?? ''; $signature = $_SERVER['HTTP_X_FRAMIQ_SIGNATURE'] ?? '';
    if (!preg_match('/^\d{1,12}$/', $time) || !preg_match('/^[0-9a-f]{32}$/', $nonce) || !preg_match('/^[0-9a-f]{128}$/', $signature)) finish(401);
    $body = (string) file_get_contents('php://input');
    // PHP drops requests above its limit without a word.
    if ((int) ($_SERVER['CONTENT_LENGTH'] ?? 0) > strlen($body)) finish(413);
    $message = implode("\n", ['framiq', $_SERVER['QUERY_STRING'] ?? '', $time, $nonce, hash('sha256', $body)]);
    if (!sodium_crypto_sign_verify_detached(hex2bin($signature), $message, hex2bin(KEY))) finish(401);
    if (abs(time() - (int) $time) > 300) finish(401);
    if (!prepare_store()) answer(['problem' => 'write'], 507);
    // Every signed request counts once. Deleting is the exception: it must work on a full disk, and doing it twice changes nothing.
    $isNew = $page === 'owner-delete' || change(folder(), 'nonces', function (array &$known) use ($nonce) {
        $known = array_filter($known, function ($time) { return $time > time() - 700; });
        if (isset($known[$nonce])) return false;
        $known[$nonce] = time();
        return true;
    });
    if (!$isNew) finish(401);

    $gallery = parameter('gallery'); $name = parameter('name');
    if ($gallery !== '' && !preg_match('/^([0-9a-f]{40}|projects)$/', $gallery)) finish(400);
    if ($name !== '' && !preg_match('/^[0-9A-Za-z-]{1,64}-(small|large|download|project)$/', $name)) finish(400);
    $input = $page === 'owner-put' || $body === '' ? [] : json_decode($body, true);
    if (!is_array($input)) finish(400);
    $folder = folder($gallery);
    // A deleted gallery never comes back, even if an upload is still running somewhere.
    $grave = folder("deleted-$gallery.php");
    $isDeleted = function () use ($grave): bool { clearstatcache(); return file_exists($grave); };

    switch (substr($page, 6)) {
    case 'check':
        // The Mac tries to read this file from outside.
        $mark = bin2hex(random_bytes(16));
        if (@file_put_contents(folder('test.php'), GUARD . $mark) === false) answer(['problem' => 'write'], 507);
        answer(['mark' => $mark, 'chunk' => largest_body()]);

    case 'files':
        $files = [];
        if ($gallery === '') finish(400);
        foreach (@scandir($folder) ?: [] as $file) if (preg_match('/^([0-9A-Za-z-]+-(?:small|large|download|project))\.php$/', $file, $parts)) $files[$parts[1]] = checksum("$folder/$file");
        answer(['files' => (object) $files]);

    case 'put':
        $offset = (int) parameter('offset'); $total = (int) parameter('total'); $sum = parameter('sum');
        if ($gallery === '' || $name === '' || !preg_match('/^[0-9a-f]{64}$/', $sum) || $total < 1 || $offset < 0 || $offset + strlen($body) > $total) finish(400);
        if ($isDeleted()) finish(410);
        if (!is_dir($folder) && !@mkdir($folder, 0700) && !is_dir($folder)) finish(507);
        // The checksum is part of the name, so an interrupted upload never continues with another version of the photo.
        $part = "$folder/$name.$sum.part.php";
        $handle = @fopen($part, 'c+b');
        if (!$handle || !flock($handle, LOCK_EX)) finish(507);
        clearstatcache();
        $size = max(fstat($handle)['size'] - picture_start(), 0);
        if ($size !== $offset) answer(['size' => $size, 'isDone' => false]);
        if ($offset === 0) { ftruncate($handle, 0); rewind($handle); $body = GUARD . $sum . "\n" . $body; } else fseek($handle, 0, SEEK_END);
        if (fwrite($handle, $body) !== strlen($body) || !fflush($handle)) { ftruncate($handle, $offset === 0 ? 0 : $offset + picture_start()); finish(507); }
        $size = ftell($handle) - picture_start();
        if ($size < $total) answer(['size' => $size, 'isDone' => false]);
        fseek($handle, picture_start());
        $hash = hash_init('sha256');
        hash_update_stream($hash, $handle);
        if (!hash_equals($sum, hash_final($hash))) { @unlink($part); finish(422); }
        if (!@rename($part, "$folder/$name.php")) finish(507);
        remove_parts($folder, $name);
        if ($isDeleted()) { remove_folder($folder); finish(410); }
        answer(['size' => $size, 'isDone' => true]);

    case 'get':
        if ($gallery === '' || $name === '') finish(400);
        send_file("$folder/$name.php", 'application/octet-stream');

    case 'publish':
        if ($gallery === '' || $gallery === 'projects' || !isset($input['title'], $input['pin'], $input['expires'], $input['photos'], $input['settings'])) finish(400);
        if ($isDeleted()) finish(410);
        $needed = [];
        foreach ($input['photos'] as $photo) {
            array_push($needed, $photo['id'] . '-small', $photo['id'] . '-large');
            if (($input['settings']['download'] ?? 'off') !== 'off') $needed[] = $photo['id'] . '-download';
        }
        $missing = array_values(array_filter($needed, function ($name) use ($folder) { return !is_file("$folder/$name.php"); }));
        if ($missing) answer(['missing' => $missing], 409);
        // PINs are never stored readable. The same PIN keeps its hash, because sessions depend on it.
        $old = read_state("$folder/gallery.php");
        $hashed = function ($pin, $before): string { return is_string($before) && password_verify((string) $pin, $before) ? $before : password_hash((string) $pin, PASSWORD_BCRYPT); };
        $input['pin'] = $hashed($input['pin'], $old['pin'] ?? null);
        foreach (['guestPIN', 'downloadPIN'] as $key) if (isset($input['settings'][$key])) $input['settings'][$key] = $hashed($input['settings'][$key], $old['settings'][$key] ?? null);
        write_json("$folder/gallery.php", $input);
        if ($isDeleted()) { remove_folder($folder); finish(410); }
        // Photos that are not part of the gallery any more do not stay here.
        $keep = array_flip($needed);
        foreach (@scandir($folder) ?: [] as $file) if (preg_match('/^(.+-(?:small|large|download))\.(?:[0-9a-f]{64}\.part\.)?php$/', $file, $parts) && (!isset($keep[$parts[1]]) || strpos($file, '.part.'))) @unlink("$folder/$file");
        answer(['isDone' => true]);

    case 'status':
        $found = [];
        foreach ($input['galleries'] ?? [] as $id) {
            if (!is_string($id) || !preg_match('/^[0-9a-f]{40}$/', $id) || !is_file(folder($id) . '/gallery.php')) continue;
            $state = read_state(folder($id) . '/state.php');
            $found[$id] = ['visits' => $state['visits'] ?? 0, 'lastVisit' => $state['lastVisit'] ?? null, 'downloaded' => $state['downloaded'] ?? [], 'picks' => (object) ($state['picks'] ?? [])];
        }
        answer(['galleries' => (object) $found]);

    case 'collect':
        // One page with links to several galleries.
        $list = parameter('list');
        if (!preg_match('/^[0-9a-f]{40}$/', $list) || !is_string($input['title'] ?? null) || !is_array($input['galleries'] ?? null)) finish(400);
        write_json(folder("list-$list.php"), ['title' => $input['title'], 'galleries' => array_values(array_filter($input['galleries'], function ($token) { return is_string($token) && preg_match('/^[0-9a-f]{40}$/', $token); }))]);
        answer(['isDone' => true]);

    case 'delete':
        if ($gallery === '') finish(400);
        if ($name === '' && $gallery !== 'projects') @file_put_contents($grave, GUARD);
        if ($name !== '') { @unlink("$folder/$name.php"); remove_parts($folder, $name); }
        elseif (is_dir($folder)) {
            // Closed at once, even if deleting takes a while.
            @unlink("$folder/gallery.php");
            remove_folder($folder);
            if (is_dir($folder)) finish(507);
        }
        answer(['isDone' => true]);
    }
    finish(404);
}

/// How much the server accepts in one request.
function largest_body(): int {
    $limits = [];
    foreach (['post_max_size', 'memory_limit'] as $name) {
        $text = trim((string) ini_get($name));
        $value = (float) $text * (['k' => 1024, 'm' => 1048576, 'g' => 1073741824][strtolower(substr($text, -1))] ?? 1);
        // A request is in memory more than once.
        if ($value > 0) $limits[] = $name === 'memory_limit' ? $value / 6 : $value * 0.9;
    }
    return (int) min(array_merge($limits, [8388608]));
}

// MARK: Pages

$file = parameter('f');
if ($file === 'gallery.css' || $file === 'client.js') {
    header('Content-Type: ' . ($file === 'client.js' ? 'text/javascript' : 'text/css') . '; charset=utf-8');
    header('Cache-Control: public, max-age=86400');
    echo $file === 'client.js' ? script() : style();
    exit;
}

// The folder has another name than the link, so the files on the server do not give the links away.
function closed_name(string $token): string { return preg_match('/^[0-9a-f]{40}$/', $token) === 1 ? substr(hash('sha256', $token), 0, 40) : 'none'; }

$list = parameter('c');
if ($list !== '') {
    $collection = read_json(folder('list-' . closed_name($list) . '.php'));
    $links = '';
    foreach ($collection['galleries'] ?? [] as $token) {
        $gallery = read_json(folder(closed_name($token)) . '/gallery.php');
        if ($gallery !== null && $gallery['expires'] > time()) $links .= '<li><a href="?g=' . $token . '">' . htmlspecialchars($gallery['title']) . '</a></li>';
    }
    http_response_code($links === '' ? 404 : 200);
    header('Content-Type: text/html; charset=utf-8');
    $title = htmlspecialchars($links === '' ? 'Dieser Link ist nicht mehr gültig. This link is no longer valid.' : $collection['title']);
    echo '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="robots" content="noindex">'
        . "<title>$title</title><link rel=\"stylesheet\" href=\"?f=gallery.css&amp;v=%BUILD%\"></head><body><main class=\"list\"><h1>$title</h1><ul>$links</ul></main></body></html>";
    exit;
}

$token = parameter('g');
$hasToken = closed_name($token) !== 'none';
$folder = folder(closed_name($token));
$gallery = $hasToken ? read_json("$folder/gallery.php") : null;
if ($gallery !== null && $gallery['expires'] <= time()) $gallery = null;
$settings = $gallery['settings'] ?? [];

if ($page === '') {
    // The same page says that the link is not valid any more.
    http_response_code($gallery === null ? 404 : 200);
    header('Content-Type: text/html; charset=utf-8');
    $languages = ['german' => 'de', 'english' => 'en'];
    echo str_replace(['<html lang="">', '%API%'], ['<html lang="' . ($languages[$settings['language'] ?? ''] ?? '') . '">', $hasToken ? "?g=$token&amp;p=" : '?p='], page());
    exit;
}
if ($gallery === null) finish(404);
// Browsers send this header only from the own page, because it is not a simple one.
if ($isPost && !isset($_SERVER['HTTP_X_FRAMIQ'])) finish(403);

// MARK: Visitors

$cookie = 'framiq-' . substr($token, 0, 8);
$session = isset($_COOKIE[$cookie]) && is_string($_COOKIE[$cookie]) ? hash('sha256', $_COOKIE[$cookie]) : '';

function visitor_input(): array {
    $body = (string) file_get_contents('php://input', false, null, 0, 8193);
    if (strlen($body) > 8192) finish(413);
    $value = json_decode($body, true);
    if (!is_array($value)) finish(400);
    return $value;
}

/// Counts wrong attempts for everyone together: 1, 2, 4 … minutes, at most an hour. Forgets them a day after the last one.
/// Only an attempt with `clears` starts from zero again. Otherwise a guest could sign in after every four guesses at the PIN of the client.
function attempt(array &$state, string $area, callable $check) {
    $own = $state['attempts'][$area] ?? [];
    if (($own['last'] ?? 0) < time() - 86400) $own = ['failures' => 0, 'until' => 0];
    if ($own['until'] > time()) return ['wait' => $own['until'] - time()];
    $result = $check();
    if ($result) { if ($result['clears']) unset($state['attempts'][$area]); return $result; }
    $own['failures']++;
    $own['last'] = time();
    if ($own['failures'] >= ALLOWED_FAILURES) $own['until'] = time() + (int) min(60 * 2 ** min($own['failures'] - ALLOWED_FAILURES, 10), 3600);
    $state['attempts'][$area] = $own;
    return ['wait' => max($own['until'] - time(), 0)];
}
function refuse(array $result): void {
    if ($result['wait'] < 1) finish(401);
    header('Retry-After: ' . $result['wait']);
    finish(429);
}

if ($page === 'login') {
    if (!$isPost) finish(405);
    $input = visitor_input();
    $pin = preg_replace('/\s/', '', is_string($input['pin'] ?? null) ? $input['pin'] : '');
    $new = bin2hex(random_bytes(20));
    $result = change($folder, 'state', function (array &$state) use ($pin, $gallery, $settings, $new) {
        $result = attempt($state, 'login', function () use ($pin, $gallery, $settings) {
            // Always compares both, so the time does not tell which one was close.
            $isClient = password_verify($pin, $gallery['pin']); $isGuest = isset($settings['guestPIN']) && password_verify($pin, $settings['guestPIN']);
            return $isClient ? ['role' => 'client', 'clears' => true] : ($isGuest ? ['role' => 'guest', 'clears' => false] : null);
        });
        if (!isset($result['role'])) return $result;
        $state['sessions'] = array_filter($state['sessions'] ?? [], function ($one) { return $one['expires'] > time(); });
        $state['sessions'][hash('sha256', $new)] = ['role' => $result['role'], 'pin' => $result['role'] === 'client' ? $gallery['pin'] : $settings['guestPIN'], 'expires' => time() + SESSION];
        $state['visits'] = ($state['visits'] ?? 0) + 1;
        $state['lastVisit'] = time();
        return $result;
    });
    if (!isset($result['role'])) refuse($result);
    // The path as the browser knows it. The name of the script differs if the server rewrites addresses.
    $path = explode('?', $_SERVER['REQUEST_URI'] ?? '/', 2)[0];
    setcookie($cookie, $new, ['expires' => time() + SESSION, 'path' => preg_match('#^/[^,;\s\x00-\x1f]*$#', $path) ? $path : '/', 'secure' => !$isLocal, 'httponly' => true, 'samesite' => 'Strict']);
    finish(204);
}

$state = read_state("$folder/state.php");
$visitor = $session === '' ? null : ($state['sessions'][$session] ?? null);
// A new PIN, or none at all for guests any more, ends what was started with the old one.
if ($visitor === null || $visitor['expires'] <= time() || $visitor['pin'] !== ($visitor['role'] === 'client' ? $gallery['pin'] : ($settings['guestPIN'] ?? null))) finish(401);
$isClient = $visitor['role'] === 'client';
$mayDownload = ($settings['download'] ?? 'off') !== 'off' && ($isClient || !empty($settings['guestsMayDownload']));
$needsPIN = isset($settings['downloadPIN']) && ($visitor['downloadPIN'] ?? null) !== $settings['downloadPIN'];

if ($page === 'photos') {
    $picks = $state['picks'] ?? [];
    $photos = array_map(function ($photo) use ($picks, $isClient) {
        // A guest does not learn what the client chose.
        $pick = $isClient ? ($picks[$photo['id']] ?? []) : [];
        return ['id' => $photo['id'], 'width' => $photo['width'], 'height' => $photo['height'], 'isLiked' => $pick['isLiked'] ?? false, 'comment' => $pick['comment'] ?? ''];
    }, $gallery['photos']);
    $known = array_column($photos, null, 'id');
    $shown = function (array $albums) use ($known): array {
        $result = [];
        foreach ($albums as $album) {
            $own = array_values(array_filter($album['photoIDs'], function ($id) use ($known) { return isset($known[$id]); }));
            if ($own) $result[] = ['title' => $album['title'], 'photoIDs' => $own];
        }
        return $result;
    };
    $result = ['title' => $gallery['title'], 'role' => $visitor['role'], 'hasLogo' => isset($settings['logo']), 'albums' => $shown($settings['albums'] ?? []), 'people' => $shown($settings['people'] ?? []), 'photos' => $photos];
    if (isset($settings['accent'])) $result['accent'] = $settings['accent'];
    if (isset($settings['coverID'], $known[$settings['coverID']])) $result['cover'] = $settings['coverID'];
    if ($mayDownload) {
        $result['downloads'] = ['needsPIN' => $needsPIN, 'used' => count($state['downloaded'] ?? [])];
        if (isset($settings['downloadLimit'])) $result['downloads']['limit'] = $settings['downloadLimit'];
    }
    answer($result);
}
if ($page === 'logo') {
    if (!isset($settings['logo'])) finish(404);
    header('Content-Type: image/png');
    header('Cache-Control: private, max-age=300');
    echo base64_decode($settings['logo']);
    exit;
}
if ($page === 'unlock') {
    if (!$isPost) finish(405);
    if (!$mayDownload || !isset($settings['downloadPIN'])) finish(403);
    $input = visitor_input();
    $pin = preg_replace('/\s/', '', is_string($input['pin'] ?? null) ? $input['pin'] : '');
    $result = change($folder, 'state', function (array &$state) use ($pin, $settings, $session) {
        $result = attempt($state, 'download', function () use ($pin, $settings) { return password_verify($pin, $settings['downloadPIN']) ? ['isRight' => true, 'clears' => true] : null; });
        if (isset($result['isRight'], $state['sessions'][$session])) $state['sessions'][$session]['downloadPIN'] = $settings['downloadPIN'];
        return $result;
    });
    if (!isset($result['isRight'])) refuse($result);
    finish(204);
}

if (!preg_match('#^photos/([0-9A-Za-z-]{1,64})(?:/(small|large|download))?$#', $page, $parts) || !in_array($parts[1], array_column($gallery['photos'], 'id'), true)) finish(404);
$id = $parts[1]; $size = $parts[2] ?? '';

if ($size === 'small' || $size === 'large') send_file("$folder/$id-$size.php", 'image/jpeg', 'private, max-age=300');
if ($size === 'download') {
    if (!$mayDownload || $needsPIN) finish(403);
    $isAllowed = change($folder, 'state', function (array &$state) use ($id, $settings) {
        $known = $state['downloaded'] ?? [];
        // Every photo counts once, however often it is downloaded.
        if (in_array($id, $known, true)) return true;
        if (isset($settings['downloadLimit']) && count($known) >= $settings['downloadLimit']) return false;
        $state['downloaded'] = array_merge($known, [$id]);
        return true;
    });
    if (!$isAllowed) finish(409);
    header('Content-Disposition: attachment');
    send_file("$folder/$id-download.php", 'image/jpeg');
}

if (!$isPost) finish(405);
if (!$isClient) finish(403);
$input = visitor_input();
$comment = $input['comment'] ?? null;
if (!is_bool($input['isLiked'] ?? null) || !is_string($comment)) finish(400);
if (preg_match_all('/./su', $comment) > 500) finish(413);
change($folder, 'state', function (array &$state) use ($id, $input, $comment) { $state['picks'][$id] = ['isLiked' => $input['isLiked'], 'comment' => trim($comment)]; });
finish(204);

// MARK: The page, the same as in the app

function page(): string { return <<<'FRAMIQ_PAGE'
%PAGE%
FRAMIQ_PAGE;
}
function style(): string { return <<<'FRAMIQ_PAGE'
%STYLE%
FRAMIQ_PAGE;
}
function script(): string { return <<<'FRAMIQ_PAGE'
%SCRIPT%
FRAMIQ_PAGE;
}
