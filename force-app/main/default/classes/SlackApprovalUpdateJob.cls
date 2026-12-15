/**
 * Posts replies to Slack response_url links (https://hooks.slack.com/...).
 * No bot token is needed for these, only Remote Site Setting "Slack_Response_Url".
 */
public class SlackApprovalUpdateJob implements Queueable, Database.AllowsCallouts {

    public class Reply {
        public String url;
        public Map<String, Object> body;
        public Reply(String url, Map<String, Object> body) {
            this.url = url;
            this.body = body;
        }
    }

    private List<Reply> replies;
    public SlackApprovalUpdateJob(List<Reply> replies) { this.replies = replies; }

    public void execute(QueueableContext ctx) {
        List<Reply> later = new List<Reply>();
        Integer sent = 0;
        for (Reply r : replies) {
            if (r == null || !SlackApprovalConfig.isSlackResponseUrl(r.url)) continue;
            if (sent >= 90) { later.add(r); continue; }
            sent++;
            sendNow(r.url, r.body);
        }
        if (!later.isEmpty() && !Test.isRunningTest()) System.enqueueJob(new SlackApprovalUpdateJob(later));
    }

    /** Synchronous post; never throws. Returns true when Slack accepted it. */
    public static Boolean sendNow(String url, Map<String, Object> body) {
        if (!SlackApprovalConfig.isSlackResponseUrl(url)) return false;
        try {
            HttpRequest req = new HttpRequest();
            req.setEndpoint(url);
            req.setMethod('POST');
            req.setHeader('Content-Type', 'application/json; charset=utf-8');
            req.setBody(JSON.serialize(body));
            req.setTimeout(10000);
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() != 200) {
                System.debug(LoggingLevel.ERROR, 'Slack response_url HTTP ' + res.getStatusCode() + ': ' + res.getBody());
                return false;
            }
            return true;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Slack response_url failed: ' + e.getMessage());
            return false;
        }
    }

    public static Map<String, Object> ephemeral(String text) {
        return new Map<String, Object>{
            'response_type' => 'ephemeral', 'replace_original' => false, 'text' => text };
    }

    public static Map<String, Object> replaceOriginal(String text) {
        return new Map<String, Object>{ 'replace_original' => true, 'text' => text };
    }
}