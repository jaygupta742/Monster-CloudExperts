@IsTest(SeeAllData = true)
private class UtmAttributionServiceTest {

    private static Account makeAccount(String email, String leadSource, Date cleverTapDate){
        Account a = new Account(
            Name = 'Utm Test',
            Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
                .get('Person_Account').getRecordTypeId(),
            Lead_Source1__c = leadSource,
            Clevertap_Date__c = cleverTapDate,
            UTM_Source__c = 'ct_src',
            UTM_Medium__c = 'ct_med'
        );
        insert a;
        return [SELECT Id, Email__c, Lead_Source1__c, Clevertap_Date__c, UTM_Source__c, UTM_Medium__c,
                UTM_Campaign__c, UTM_Content__c, UTM_Term__c FROM Account WHERE Id = :a.Id];
    }

    @IsTest
    static void cleverTapLeadIsTaggedAndStamped(){
        Account incoming = new Account(Lead_Source1__c = 'Clever Tap', UTM_Source__c = 'x');
        UtmAttributionService.Snapshot snap = UtmAttributionService.prepare(incoming, null);
        System.assertEquals(System.today(), incoming.Clevertap_Date__c);
        System.assertEquals(false, snap.retained);
    }

    @IsTest
    static void organicDoesNotOverwriteWithinSevenDays(){
        Account existing = makeAccount('ct1@test.com', 'Clever Tap', System.today().addDays(-7));
        Account incoming = new Account(Lead_Source1__c = 'ECOMM', UTM_Source__c = 'organic', UTM_Medium__c = 'seo');
        UtmAttributionService.Snapshot snap = UtmAttributionService.prepare(incoming, existing);
        System.assertEquals('Clever Tap', incoming.Lead_Source1__c);
        System.assertEquals('ct_src', incoming.UTM_Source__c);
        System.assertEquals('ct_med', incoming.UTM_Medium__c);
        System.assertEquals(true, snap.retained);
        System.assertEquals('organic', snap.source);
    }

    @IsTest
    static void organicOverwritesAfterSevenDays(){
        Account existing = makeAccount('ct2@test.com', 'Clever Tap', System.today().addDays(-8));
        Account incoming = new Account(Lead_Source1__c = 'ECOMM', UTM_Source__c = 'organic');
        UtmAttributionService.Snapshot snap = UtmAttributionService.prepare(incoming, existing);
        System.assertEquals('ECOMM', incoming.Lead_Source1__c);
        System.assertEquals('organic', incoming.UTM_Source__c);
        System.assertEquals(false, snap.retained);
    }

    @IsTest
    static void historyKeepsEveryTouch(){
        Account a = makeAccount('hist@test.com', 'ECOMM', null);
        for (Integer i = 1; i <= 5; i++){
            UtmAttributionService.Snapshot s = new UtmAttributionService.Snapshot();
            s.source = 'src' + i;
            UtmAttributionService.recordHistory(new Map<Id, UtmAttributionService.Snapshot>{a.Id => s});
        }
        List<UTM_History__c> rows = [SELECT UTM_Source__c FROM UTM_History__c WHERE Account__c = :a.Id];
        System.assertEquals(5, rows.size());
        Set<String> sources = new Set<String>();
        for (UTM_History__c r : rows) sources.add(r.UTM_Source__c);
        System.assert(sources.containsAll(new List<String>{'src1', 'src2', 'src3', 'src4', 'src5'}));
    }

    @IsTest
    static void integrationSourcesAccumulateWithoutDuplicates(){
        Account existing = new Account(Integration_Sources__c = 'CLEVERTAP');
        Account incoming = new Account();
        UtmAttributionService.prepare(incoming, existing, 'MONSTER_B2C');
        System.assertEquals(new Set<String>{'CLEVERTAP', 'MONSTER_B2C'}, new Set<String>(incoming.Integration_Sources__c.split(';')));
        System.assertEquals('MONSTER_B2C_' + Datetime.now().format('yyyy-MM-dd'), incoming.Integration_Tag__c);

        Account again = new Account();
        UtmAttributionService.prepare(again, new Account(Integration_Sources__c = 'CLEVERTAP;MONSTER_B2C'), 'CLEVERTAP');
        System.assertEquals(2, again.Integration_Sources__c.split(';').size());
        System.assertEquals('CLEVERTAP_' + Datetime.now().format('yyyy-MM-dd'), again.Integration_Tag__c);
    }

    @IsTest
    static void sanitizePayloadDropsNonObjectSlotOnly(){
        String cleaned = UtmAttributionService.sanitizePayload(
            '[{"Email":"a@b.com","preferredSlot":[]},{"Email":"c@d.com","preferredSlot":"","leadType":"X"},'
            + '{"Email":"e@f.com","preferredSlot":{"type":"specific","startTime":"1794025800000","endTime":"1794029400000"}}]');
        List<Object> rows = (List<Object>) JSON.deserializeUntyped(cleaned);
        System.assertEquals(3, rows.size());
        System.assertEquals(false, ((Map<String, Object>) rows[0]).containsKey('preferredSlot'));
        System.assertEquals(false, ((Map<String, Object>) rows[1]).containsKey('preferredSlot'));
        System.assertEquals('X', ((Map<String, Object>) rows[1]).get('leadType'));
        System.assertEquals('specific', ((Map<String, Object>) ((Map<String, Object>) rows[2]).get('preferredSlot')).get('type'));
    }

    @IsTest
    static void sanitizePayloadToleratesInvisibleSpaces(){
        String em = String.fromCharArray(new List<Integer>{8195});
        String nbsp = String.fromCharArray(new List<Integer>{160});
        String cleaned = UtmAttributionService.sanitizePayload('[' + nbsp + '{"Email":"a@b.com"}' + em + '\n]');
        List<Object> rows = (List<Object>) JSON.deserializeUntyped(cleaned);
        System.assertEquals(1, rows.size());
        System.assertEquals('a@b.com', ((Map<String, Object>) rows[0]).get('Email'));
    }
}
