public class SlackPostJob implements Queueable, Database.AllowsCallouts {

    public class Msg {
        public String channel;
        public String text;
        public String threadTs;
        public String mentionEmail;
        public Msg(String channel, String text, String threadTs) {
            this.channel = channel; this.text = text; this.threadTs = threadTs;
        }
    }

    private List<Msg> msgs;
    public SlackPostJob(List<Msg> msgs) { this.msgs = msgs; }

    public void execute(QueueableContext ctx) {
        for (Msg m : msgs) {
            try {
                String text = m.text;
                if (String.isNotBlank(m.mentionEmail)) {
                    Map<String, Object> u = SlackApi.get('users.lookupByEmail',
                        new Map<String, String>{ 'email' => m.mentionEmail });
                    if (u.get('ok') == true) {
                        text = '<@' + ((Map<String, Object>) u.get('user')).get('id') + '> ' + text;
                    }
                }
                Map<String, Object> body = new Map<String, Object>{ 'channel' => m.channel, 'text' => text };
                if (String.isNotBlank(m.threadTs)) {
                    body.put('thread_ts', m.threadTs);
                    body.put('reply_broadcast', true);
                }
                Map<String, Object> r = SlackApi.post('chat.postMessage', body);
                if (r.get('ok') != true) System.debug(LoggingLevel.ERROR, 'Slack post failed: ' + r.get('error'));
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'SlackPostJob: ' + e.getMessage());
            }
        }
    }
}