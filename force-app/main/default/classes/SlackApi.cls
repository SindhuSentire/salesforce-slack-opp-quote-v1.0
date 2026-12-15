public with sharing class SlackApi {

    public static Map<String, Object> post(String method, Map<String, Object> body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/' + method);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json; charset=utf-8');
        req.setBody(JSON.serialize(body));
        req.setTimeout(20000);
        return send(req);
    }

    public static Map<String, Object> get(String method, Map<String, String> params) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/' + method + '?' + toQuery(params));
        req.setMethod('GET');
        req.setTimeout(20000);
        return send(req);
    }

    /** Form-encoded POST – required by files.getUploadURLExternal / files.completeUploadExternal */
    public static Map<String, Object> postForm(String method, Map<String, String> params) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/' + method);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/x-www-form-urlencoded');
        req.setBody(toQuery(params));
        req.setTimeout(30000);
        return send(req);
    }

    /** Sends raw bytes to the upload_url returned by files.getUploadURLExternal */
    public static void uploadBytes(String uploadUrl, Blob data) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_Files' + uploadUrl.substringAfter('files.slack.com'));
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/octet-stream');
        req.setBodyAsBlob(data);
        req.setTimeout(60000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new CalloutException('Slack upload HTTP ' + res.getStatusCode() + ': ' + res.getBody());
        }
    }

    /** Downloads a private Slack file (url_private_download) */
    public static Blob download(String privateUrl) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_Files' + privateUrl.substringAfter('files.slack.com'));
        req.setMethod('GET');
        req.setTimeout(60000);
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new CalloutException('Slack download HTTP ' + res.getStatusCode());
        }
        String ct = res.getHeader('Content-Type');
        if (ct != null && ct.startsWith('text/html')) {
            throw new CalloutException('Slack returned a login page instead of the file. Check files:read scope and that the bot is in the channel.');
        }
        return res.getBodyAsBlob();
    }

    /** Uploads a file into a channel (optionally inside a thread). Returns the Slack file id. */
    public static String shareFile(String channelId, String threadTs, String fileName,
                                   String title, Blob data, String comment) {
        Map<String, Object> u = postForm('files.getUploadURLExternal', new Map<String, String>{
            'filename' => fileName, 'length' => String.valueOf(data.size())
        });
        if (u.get('ok') != true) throw new CalloutException('getUploadURLExternal: ' + u.get('error'));
        uploadBytes((String) u.get('upload_url'), data);
        String fileId = (String) u.get('file_id');

        Map<String, String> p = new Map<String, String>{
            'files' => JSON.serialize(new List<Object>{ new Map<String, Object>{ 'id' => fileId, 'title' => title } }),
            'channel_id' => channelId
        };
        if (String.isNotBlank(threadTs)) p.put('thread_ts', threadTs);
        if (String.isNotBlank(comment)) p.put('initial_comment', comment);
        Map<String, Object> c = postForm('files.completeUploadExternal', p);
        if (c.get('ok') != true) throw new CalloutException('completeUploadExternal: ' + c.get('error'));
        return fileId;
    }

    /** Our own Slack team id – used to tell customer (Slack Connect) messages apart */
    public static String teamId() {
        Map<String, Object> a = get('auth.test', new Map<String, String>());
        return (String) a.get('team_id');
    }

    private static String toQuery(Map<String, String> params) {
        List<String> parts = new List<String>();
        for (String k : params.keySet()) {
            if (params.get(k) != null) parts.add(k + '=' + EncodingUtil.urlEncode(params.get(k), 'UTF-8'));
        }
        return String.join(parts, '&');
    }

    private static Map<String, Object> send(HttpRequest req) {
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() != 200) {
            throw new CalloutException('Slack HTTP ' + res.getStatusCode() + ': ' + res.getBody());
        }
        return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    }
}