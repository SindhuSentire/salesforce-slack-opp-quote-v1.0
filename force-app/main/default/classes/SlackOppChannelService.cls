public with sharing class SlackOppChannelService {
	// Bot user ID (starts with U), NOT the D… DM channel ID
        static final String EXTRA_BOT_USER_ID = 'D0CP5H0AT5G';
    //@InvocableMethod(label='Create Slack channel and invite district')
    public static void run(List<Id> oppIds) {
        for (Id oppId : oppIds) {
            System.enqueueJob(new SlackOppChannelJob(oppId));
        }
    }

    public class SlackOppChannelJob implements Queueable, Database.AllowsCallouts {

        Id oppId;
        public SlackOppChannelJob(Id oppId) { this.oppId = oppId; }

        public void execute(QueueableContext ctx) {
            Opportunity opp = [
                SELECT Id, Name, Owner.Email, Account.Owner.Email, Slack_Channel_Id__c,
                       (SELECT Contact.Email FROM OpportunityContactRoles)
                FROM Opportunity WHERE Id = :oppId
            ];

            // NEW: the Opportunity already has a channel (copied from its Lead): never create a second one
            if (String.isNotBlank(opp.Slack_Channel_Id__c)) return;

            try {
                // 1. Create channel
                String chName = 'opp-' + opp.Name.toLowerCase().replaceAll('[^a-z0-9]+', '-').left(70);
                Map<String, Object> ch = call('conversations.create',
                    new Map<String, Object>{ 'name' => chName, 'is_private' => false });
                String channelId = (String) ((Map<String, Object>) ch.get('channel')).get('id');

                // 2. Add internal users
                /*List<String> ids = new List<String>{
                    lookupUser(opp.Owner.Email), lookupUser(opp.Account.Owner.Email) };
                call('conversations.invite',
                    new Map<String, Object>{ 'channel' => channelId, 'users' => String.join(ids, ',') });*/

                // 2. Add internal users + the bot
                List<String> ids = new List<String>();
                for (String email : new List<String>{ opp.Owner.Email, opp.Account?.Owner?.Email }) {
                    String slackId = lookupUser(email);
                    if (slackId != null && !ids.contains(slackId)) ids.add(slackId);
                }

                // Add the bot unless it's the caller (the creator is already a member)
                /*String selfId = (String) call('auth.test', new Map<String, Object>()).get('user_id');
                if (String.isNotBlank(EXTRA_BOT_USER_ID)
                        && EXTRA_BOT_USER_ID != selfId
                        && !ids.contains(EXTRA_BOT_USER_ID)) {
                    ids.add(EXTRA_BOT_USER_ID);
                }*/
                if (!ids.isEmpty()) {
                    call('conversations.invite',
                        new Map<String, Object>{ 'channel' => channelId, 'users' => String.join(ids, ',') });
                }

                // 3. Slack Connect invite to the district contact
                String districtEmail = opp.OpportunityContactRoles[0].Contact.Email;
                Map<String, Object> inv = call('conversations.inviteShared',
                    new Map<String, Object>{ 'channel' => channelId, 'emails' => districtEmail,
                                             'external_limited' => false });

                // 4. Welcome message
                call('chat.postMessage', new Map<String, Object>{
                    'channel' => channelId,
                    'text' => 'Welcome! This is the shared channel for ' + opp.Name + '.' });

                // 5. Save on the Opportunity
                update new Opportunity(Id = oppId,
                    Slack_Channel_Id__c = channelId,
                    Slack_Invite_Id__c = (String) inv.get('invite_id'),
                    Slack_Invite_Status__c = 'Invited');
            } catch (Exception e) {
                update new Opportunity(Id = oppId,
                    Slack_Invite_Status__c = 'Failed', Slack_Error__c = e.getMessage().left(255));
            }
        }
    }

    static String lookupUser(String email) {
        if (String.isBlank(email)) return null;

        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/users.lookupByEmail?email='
                        + EncodingUtil.urlEncode(email, 'UTF-8'));
        req.setMethod('GET');
        req.setTimeout(20000);

        Map<String, Object> r = (Map<String, Object>)
            JSON.deserializeUntyped(new Http().send(req).getBody());

        if (r.get('ok') != true) {
            // users_not_found = no Slack user with that email; skip instead of failing
            System.debug('Slack lookup failed for ' + email + ': ' + r.get('error'));
            return null;
        }
        return (String) ((Map<String, Object>) r.get('user')).get('id');
    }

    static Map<String, Object> call(String method, Map<String, Object> body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint('callout:Slack_API/' + method);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json; charset=utf-8');
        req.setBody(JSON.serialize(body));
        HttpResponse res = new Http().send(req);
        Map<String, Object> r = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
        if (r.get('ok') != true) {
            throw new CalloutException(method + ' failed: ' + r.get('error'));
        }
        return r;
    }
}