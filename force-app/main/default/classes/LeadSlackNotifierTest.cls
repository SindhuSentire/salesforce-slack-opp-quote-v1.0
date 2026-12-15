@IsTest
private class LeadSlackNotifierTest {

    class SlackMock implements HttpCalloutMock {
        Boolean userFound;
        List<HttpRequest> requests = new List<HttpRequest>();
        SlackMock(Boolean userFound) { this.userFound = userFound; }

        public HttpResponse respond(HttpRequest req) {
            requests.add(req);
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            if (req.getEndpoint().contains('users.lookupByEmail')) {
                res.setBody(userFound
                    ? '{"ok":true,"user":{"id":"U123TEST"}}'
                    : '{"ok":false,"error":"users_not_found"}');
            } else {
                res.setBody('{"ok":true,"channel":"D123","ts":"1.0"}');
            }
            return res;
        }

        Integer posts() {
            Integer n = 0;
            for (HttpRequest r : requests) if (r.getEndpoint().endsWith('chat.postMessage')) n++;
            return n;
        }
    }

    @IsTest
    static void sendsDmToOwnerOnInsert() {
        SlackMock mock = new SlackMock(true);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        insert new Lead(LastName = 'Rivera', Company = 'Acme Schools', Email = 'rivera@example.com');
        Test.stopTest();

        Assert.areEqual(1, mock.posts(), 'Owner should get one DM');
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(
            mock.requests[mock.requests.size() - 1].getBody());
        Assert.areEqual('U123TEST', body.get('channel'), 'DM goes to the owner Slack user ID');
    }

    @IsTest
    static void skipsWhenOwnerHasNoSlackUser() {
        SlackMock mock = new SlackMock(false);
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        insert new Lead(LastName = 'Chen', Company = 'Beta District');
        Test.stopTest();

        Assert.areEqual(0, mock.posts(), 'No DM when the owner has no Slack account');
    }

    @IsTest
    static void bulkInsertLooksUpOwnerOnce() {
        SlackMock mock = new SlackMock(true);
        Test.setMock(HttpCalloutMock.class, mock);

        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < 20; i++) {
            leads.add(new Lead(LastName = 'Bulk ' + i, Company = 'Gamma ' + i));
        }

        Test.startTest();
        insert leads;
        Test.stopTest();

        Assert.areEqual(20, mock.posts(), 'One DM per Lead');
        Assert.areEqual(21, mock.requests.size(), 'Owner lookup is cached: 1 lookup + 20 posts');
    }

    @IsTest
    static void messageEscapesSpecialCharacters() {
        Lead l = new Lead(LastName = 'O<Brien>', Company = 'A & B');
        Map<String, Object> msg = LeadSlackNotifier.buildMessage('U1', l, 'https://example.my.salesforce.com');
        String json = JSON.serialize(msg);
        Assert.isTrue(json.contains('A &amp; B'), 'Ampersand escaped for Slack mrkdwn');
    }
}