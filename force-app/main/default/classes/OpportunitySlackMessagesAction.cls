public with sharing class OpportunitySlackMessagesAction {

    public class Request {
        @InvocableVariable(required=true label='Opportunity Id'
            description='Opportunity record Id returned by Get Quote for Customer Response')
        public Id opportunityId;

        @InvocableVariable(label='Max Messages'
            description='How many recent messages to read. Default 50, maximum 200.')
        public Integer maxMessages;
    }

    public class Result {
        @InvocableVariable(label='Messages'
            description='Recent messages from the Opportunity Slack channel, oldest first. Each line starts with [CUSTOMER], [VOLTLINE] or [BOT].')
        public String messages;
    }

    @InvocableMethod(label='Get Customer Messages for Opportunity'
        description='Reads recent messages from the Opportunity Slack channel and marks which ones were written by the customer.'
        callout=true)
    public static List<Result> run(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Result out = new Result();
            try {
                out.messages = readChannel(r);
            } catch (Exception e) {
                out.messages = 'Could not read Slack messages: ' + e.getMessage();
            }
            results.add(out);
        }
        return results;
    }

    private static String readChannel(Request r) {
        Opportunity opp = [SELECT Slack_Channel_Id__c FROM Opportunity WHERE Id = :r.opportunityId];
        if (String.isBlank(opp.Slack_Channel_Id__c)) return 'This opportunity has no Slack channel.';

        // Our own Slack team ID, used to tell customer messages apart
        Map<String, Object> auth = SlackApi.get('auth.test', new Map<String, String>());
        String ourTeam = (String) auth.get('team_id');

        Integer lim = (r.maxMessages == null || r.maxMessages <= 0) ? 50 : Math.min(r.maxMessages, 200);
        Map<String, Object> res = SlackApi.get('conversations.history', new Map<String, String>{
            'channel' => opp.Slack_Channel_Id__c, 'limit' => String.valueOf(lim)
        });
        if (res.get('ok') != true) return 'Slack error: ' + res.get('error');

        List<Object> msgs = (List<Object>) res.get('messages');
        if (msgs.isEmpty()) return 'No messages in the channel yet.';

        Map<String, String> names = new Map<String, String>();
        List<String> lines = new List<String>();
        for (Integer i = msgs.size() - 1; i >= 0; i--) {                 // oldest first
            Map<String, Object> m = (Map<String, Object>) msgs[i];
            String subtype = (String) m.get('subtype');
            if (subtype != null && subtype != 'bot_message') continue;    // skip joins etc.

            String ts = (String) m.get('ts');
            String timeStmp = Datetime.newInstance(Long.valueOf(ts.substringBefore('.')) * 1000)
                                  .format('yyyy-MM-dd HH:mm');
            String label;
            String who;
            if (m.get('bot_id') != null || m.get('user') == null) {
                label = '[BOT]';
                who = 'Bot';
            } else {
                String team = (String) m.get('user_team');
                if (team == null) team = (String) m.get('team');
                label = (team != null && ourTeam != null && team != ourTeam) ? '[CUSTOMER]' : '[VOLTLINE]';
                who = userName((String) m.get('user'), names);
            }
            lines.add(label + ' [' + timeStmp + '] ' + who + ': ' + m.get('text'));
        }
        return String.join(lines, '\n');
    }

    private static String userName(String userId, Map<String, String> cache) {
        if (cache.containsKey(userId)) return cache.get(userId);
        String name = userId;
        if (cache.size() < 20) {
            Map<String, Object> u = SlackApi.get('users.info', new Map<String, String>{ 'user' => userId });
            if (u.get('ok') == true) {
                Map<String, Object> user = (Map<String, Object>) u.get('user');
                Map<String, Object> profile = (Map<String, Object>) user.get('profile');
                name = String.isNotBlank((String) profile.get('real_name'))
                       ? (String) profile.get('real_name') : (String) user.get('name');
            }
        }
        cache.put(userId, name);
        return name;
    }
}