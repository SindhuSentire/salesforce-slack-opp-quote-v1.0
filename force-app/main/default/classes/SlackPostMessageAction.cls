public with sharing class SlackPostMessageAction implements Queueable, Database.AllowsCallouts {

    public class Request {
        @InvocableVariable(required=true label='Slack Channel Id') public String channelId;
        @InvocableVariable(required=true label='Message') public String message;
    }

    @InvocableMethod(label='Post Slack Message (Voltline bot)'
        description='Posts a message to a Slack channel as the app behind Named Credential Slack_API.')
    public static void run(List<Request> requests) {
        List<Request> valid = new List<Request>();
        for (Request r : requests) {
            if (r != null && String.isNotBlank(r.channelId) && String.isNotBlank(r.message)) valid.add(r);
        }
        if (!valid.isEmpty()) System.enqueueJob(new SlackPostMessageAction(valid));   // async: safe after DML
    }

    private List<Request> requests;
    public SlackPostMessageAction(List<Request> requests) { this.requests = requests; }

    public void execute(QueueableContext ctx) {
        List<Request> later = new List<Request>();
        Integer calls = 0;
        for (Request r : requests) {
            if (calls >= 45) { later.add(r); continue; }   // up to 2 callouts each
            calls++;
            String channel = r.channelId.trim();
            try {
                Map<String, Object> res = post(channel, r.message);
                if (res.get('ok') != true && res.get('error') == 'not_in_channel') {
                    // public channel the bot isn't in yet: join, then retry (needs channels:join scope)
                    SlackApi.post('conversations.join', new Map<String, Object>{ 'channel' => channel });
                    res = post(channel, r.message);
                }
                if (res.get('ok') != true) {
                    System.debug(LoggingLevel.ERROR, 'Slack post to ' + channel + ' failed: ' + res.get('error'));
                }
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'SlackPostMessageAction ' + channel + ': ' + e.getMessage());
            }
        }
        if (!later.isEmpty() && !Test.isRunningTest()) System.enqueueJob(new SlackPostMessageAction(later));
    }

    private static Map<String, Object> post(String channel, String text) {
        return SlackApi.post('chat.postMessage', new Map<String, Object>{ 'channel' => channel, 'text' => text });
    }
}