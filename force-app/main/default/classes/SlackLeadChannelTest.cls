@IsTest
private class SlackLeadChannelTest {

    /** Answers every Slack method used here; script one failure per method with failNext. */
    class SlackMock implements HttpCalloutMock {
        List<HttpRequest> requests = new List<HttpRequest>();
        Map<String, String> failNext = new Map<String, String>();

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            String method = methodOf(req);
            String body;
            if (failNext.containsKey(method)) {
                body = '{"ok":false,"error":"' + failNext.remove(method) + '"}';
            } else if (method == 'conversations.create') {
                body = '{"ok":true,"channel":{"id":"C0TEST"}}';
            } else if (method == 'users.lookupByEmail') {
                body = '{"ok":true,"user":{"id":"U0OWNER"}}';
            } else if (method == 'conversations.inviteShared') {
                body = '{"ok":true,"invite_id":"I0TEST"}';
            } else {
                body = '{"ok":true}';
            }
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setBody(body);
            return res;
        }

        String methodOf(HttpRequest req) {
            return req.getEndpoint().substringAfterLast('/').substringBefore('?');
        }

        Integer count(String method) {
            Integer n = 0;
            for (HttpRequest r : requests) if (methodOf(r) == method) n++;
            return n;
        }

        List<Map<String, Object>> bodies(String method) {
            List<Map<String, Object>> out = new List<Map<String, Object>>();
            for (HttpRequest r : requests) {
                if (methodOf(r) == method && String.isNotBlank(r.getBody())) {
                    out.add((Map<String, Object>) JSON.deserializeUntyped(r.getBody()));
                }
            }
            return out;
        }

        Integer messagesTo(String channelId) {
            Integer n = 0;
            for (Map<String, Object> b : bodies('chat.postMessage')) {
                if (String.valueOf(b.get('channel')) == channelId) n++;
            }
            return n;
        }
    }

    static SlackMock install() {
        SlackMock m = new SlackMock();
        Test.setMock(HttpCalloutMock.class, m);
        return m;
    }

    static Lead newLead(String lastName, String email) {
        return new Lead(FirstName = 'Pat', LastName = lastName, Company = 'Acme', Email = email);
    }

    @IsTest
    static void leadCreatesChannelInvitesOwnerAndCustomerAndWelcomes() {
        SlackMock mock = install();
        Lead l = newLead('Rivera', 'rivera@example.com');

        Test.startTest();
        insert l;
        Test.stopTest();

        Lead r = [SELECT Slack_Channel_Id__c, Slack_Invite_Id__c, Slack_Invite_Status__c, Slack_Error__c
                  FROM Lead WHERE Id = :l.Id];
        Assert.areEqual('C0TEST', r.Slack_Channel_Id__c);
        Assert.areEqual('I0TEST', r.Slack_Invite_Id__c);
        Assert.areEqual('Invited', r.Slack_Invite_Status__c);
        Assert.isNull(r.Slack_Error__c);

        Assert.areEqual('pat-rivera', mock.bodies('conversations.create')[0].get('name'));
        Assert.areEqual(1, mock.count('conversations.invite'), 'Lead Owner added');
        Assert.areEqual('rivera@example.com', mock.bodies('conversations.inviteShared')[0].get('emails'));
        Assert.areEqual(1, mock.messagesTo('C0TEST'), 'Welcome message in the Lead channel');
    }

    @IsTest
    static void leadWithoutEmailGetsChannelOnly() {
        SlackMock mock = install();
        Lead l = newLead('NoMail', null);

        Test.startTest();
        insert l;
        Test.stopTest();

        Assert.areEqual('No Email', [SELECT Slack_Invite_Status__c FROM Lead WHERE Id = :l.Id].Slack_Invite_Status__c);
        Assert.areEqual(0, mock.count('conversations.inviteShared'));
    }

    @IsTest
    static void takenNameRetriesWithSuffix() {
        SlackMock mock = install();
        mock.failNext.put('conversations.create', 'name_taken');
        Lead l = newLead('Dup', 'dup@example.com');

        Test.startTest();
        insert l;
        Test.stopTest();

        List<Map<String, Object>> creates = mock.bodies('conversations.create');
        Assert.areEqual(2, creates.size());
        Assert.isTrue(String.valueOf(creates[1].get('name')).endsWith(String.valueOf(l.Id).right(4).toLowerCase()));
        Assert.areEqual('C0TEST', [SELECT Slack_Channel_Id__c FROM Lead WHERE Id = :l.Id].Slack_Channel_Id__c);
    }

    @IsTest
    static void inviteFailureKeepsChannelAndSavesError() {
        SlackMock mock = install();
        mock.failNext.put('conversations.inviteShared', 'missing_scope');
        Lead l = newLead('Scope', 'scope@example.com');

        Test.startTest();
        insert l;
        Test.stopTest();

        Lead r = [SELECT Slack_Channel_Id__c, Slack_Invite_Status__c, Slack_Error__c FROM Lead WHERE Id = :l.Id];
        Assert.areEqual('Failed', r.Slack_Invite_Status__c);
        Assert.areEqual('C0TEST', r.Slack_Channel_Id__c);
        Assert.isTrue(r.Slack_Error__c.contains('missing_scope'));
    }

    @IsTest
    static void opportunityWithChannelGetsWelcomeButNoNewChannel() {
        SlackMock mock = install();
        Opportunity o = new Opportunity(Name = 'Acme Renewal', StageName = 'Qualification',
            CloseDate = Date.today().addDays(30), Amount = 5000, Slack_Channel_Id__c = 'C0LEAD');

        Test.startTest();
        insert o;
        Test.stopTest();

        Assert.areEqual(0, mock.count('conversations.create'), 'Channel already exists: no new one');
        Assert.areEqual(1, mock.messagesTo('C0LEAD'), 'Opportunity welcome in the Lead channel');
        String text = String.valueOf(mock.bodies('chat.postMessage')[0].get('text'));
        Assert.isTrue(text.contains('Opportunity Acme Renewal has been created from this lead'));
    }

    @IsTest
    static void conversionCopiesChannelToOpportunityAndWelcomes() {
        SlackMock mock = install();
        LeadSlackTriggerHandler.skipChannelJob = true; // pretend the Lead job already ran
        Lead l = newLead('Convert', 'convert@example.com');
        l.Slack_Channel_Id__c = 'C0LEAD';
        insert l;

        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(l.Id);
        lc.setConvertedStatus([SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);

        Test.startTest();
        Database.LeadConvertResult res = Database.convertLead(lc);
        Test.stopTest();

        Opportunity o = [SELECT Slack_Channel_Id__c FROM Opportunity WHERE Id = :res.getOpportunityId()];
        Assert.areEqual('C0LEAD', o.Slack_Channel_Id__c, 'Channel copied from the Lead');
        Assert.areEqual(0, mock.count('conversations.create'), 'No Opportunity channel created');
        Assert.areEqual(1, mock.messagesTo('C0LEAD'), 'Opportunity welcome sent once');
    }

    @IsTest
    static void opportunityWithoutChannelStillCreatesOneAtQualification() {
        SlackMock mock = install();
        Opportunity o = new Opportunity(Name = 'Direct Deal', StageName = 'Prospecting',
            CloseDate = Date.today().addDays(30));
        insert o;
        Contact c = new Contact(LastName = 'District', Email = 'district@example.com');
        insert c;
        insert new OpportunityContactRole(OpportunityId = o.Id, ContactId = c.Id, IsPrimary = true);

        Test.startTest();
        o.StageName = 'Qualification';
        update o;
        Test.stopTest();

        Assert.areEqual(1, mock.count('conversations.create'));
        Assert.areEqual('C0TEST', [SELECT Slack_Channel_Id__c FROM Opportunity WHERE Id = :o.Id].Slack_Channel_Id__c);
    }
}