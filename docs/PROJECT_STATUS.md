# T5-15 — stan projektu

## Cel

Projekt pokazuje trzy odseparowane środowiska (`dev`, `stage`, `prod`) w jednym koncie AWS. Dostęp jest ograniczany tagami IAM i zasobów, rolami oraz permission boundary. Główny scenariusz demonstracyjny to próba użycia roli jednego środowiska do uzyskania dostępu do zasobu innego środowiska.

## Zaimplementowane elementy

### Infrastruktura S3

Terraform zarządza trzema bucketami w regionie `eu-north-1`:

- `environment-control-dev-t5-15-5712`
- `environment-control-stage-t5-15-5712`
- `environment-control-prod-t5-15-5712`

Każdy bucket ma tagi `Project=T5-15`, `Environment=<dev|stage|prod>` i `ManagedBy=Terraform`. Włączone jest wersjonowanie, blokada publicznego dostępu oraz funkcja ABAC S3, która domyślnie jest wyłączona. Domyślne szyfrowanie nowych obiektów używa SSE-KMS i klucza przypisanego do środowiska; aktywny jest też S3 Bucket Key. Obiekty zapisane wcześniej nie są automatycznie szyfrowane ponownie.

### Role i ograniczenia dostępu

Terraform tworzy trzy role: `environment-control-dev-role`, `environment-control-stage-role` i `environment-control-prod-role`. Każda rola ma tag `Environment` odpowiadający środowisku i może być przyjęta przez skonfigurowanego operatora IAM (domyślnie użytkownika `admin`).

Do ról przypięta jest polityka dająca dostęp do listowania właściwego bucketa oraz odczytu i zapisu jego obiektów. Nazwa zasobu S3 w polityce wynika z tagu `Environment` roli; przy operacjach na buckecie polityka porównuje też tag zasobu `Environment` z tagiem roli. Wspólna permission boundary ogranicza maksymalne uprawnienia tych ról do tych samych operacji S3. Permission boundary sama nie przyznaje uprawnień — przyznaje je przypięta polityka dostępu.

Konfiguracja ról i polityk znajduje się w `terraform/iam.tf`, a konfiguracja bucketów, ABAC i szyfrowania w `terraform/main.tf`. Provider AWS Terraform jest przypięty do wersji `~> 6.0` ze względu na zasób `aws_s3_bucket_abac`.

### KMS

Terraform tworzy trzy symetryczne klucze KMS z automatyczną rotacją i aliasami `alias/environment-control-dev`, `alias/environment-control-stage` oraz `alias/environment-control-prod`. Klucze mają tagi środowiska. Ich polityki pozwalają delegować dostęp z konta AWS oraz przyznają operacje kryptograficzne właściwej roli. Polityka IAM i permission boundary dodatkowo wymagają zgodności tagu roli z tagiem klucza.

Klucze są używane przez domyślne szyfrowanie SSE-KMS odpowiednich bucketów. Test uruchom poleceniem `.\scripts\test-kms-access.ps1` z katalogu głównego projektu.

### Panel statusu

`frontend/` i `backend/` zawierają lokalny panel odczytujący status bucketów, wersjonowanie, blokadę publicznego dostępu, ABAC i nazwy ról. Backend korzysta z AWS CLI i profilu `dev-profile`. Panel nie zapisuje danych do AWS. Nie jest to jeszcze wdrożona aplikacja webowa ani niezależny mechanizm kontroli dostępu — profil backendu ma uprawnienia operatora.

Uruchomienie:

```powershell
python backend/server.py
```

Otwórz `http://127.0.0.1:8000`.

## Jak działają próby izolacji

Uruchom z głównego katalogu repozytorium:

```powershell
.\scripts\test-isolation.ps1
```

Skrypt pobiera numer konta przez AWS CLI, a następnie dla każdej z trzech ról wywołuje `sts assume-role`. Tymczasowe poświadczenia roli są ustawiane tylko w procesie skryptu. Skrypt wykonuje `s3api head-bucket` dla wszystkich trzech bucketów:

| Rola | Własny bucket | Pozostałe dwa buckety |
|---|---|---|
| `dev` | dozwolone | oczekiwane `AccessDenied` |
| `stage` | dozwolone | oczekiwane `AccessDenied` |
| `prod` | dozwolone | oczekiwane `AccessDenied` |

`OK` oznacza, że wynik zgadza się z oczekiwaniem. Skrypt nie zapisuje ani nie usuwa obiektów. Po sprawdzeniu bucketów wyszukuje klucz pod prefiksem `releases/` we własnym buckecie i używa `head-object` do testu dostępu do tego samego klucza we wszystkich trzech bucketach. `HeadObject` wymaga `s3:GetObject`, więc test potwierdza dostęp do obiektu bez tworzenia zmian w S3. Gdy brak artefaktu `releases/`, część obiektowa zostaje pominięta. Na końcu skrypt przywraca wcześniejsze zmienne środowiskowe AWS.

Test KMS sprawdza, czy domyślne szyfrowanie każdego bucketa wskazuje jego klucz. Następnie przyjmuje role środowiskowe i sprawdza, czy każda może wykonać `GenerateDataKey` i `Decrypt` na własnym kluczu oraz czy dostaje odmowę na pozostałych. Porównuje wynik odszyfrowania z wygenerowanymi danymi testowymi. Tymczasowy plik z ciphertext jest usuwany po wykonaniu testu.

Użytkownik potwierdził pomyślne wykonanie rozszerzonego `scripts/test-isolation.ps1`, obejmującego bucket-level i object-level checks. Wcześniejszy zapisany wynik bucket-level wynosił dziewięć `OK`: trzy dozwolone próby własnego bucketa i sześć oczekiwanych odmów. Test KMS przeszedł próbę własnego klucza, dwie odmowy dla każdej roli oraz kontrolę szyfrowania bucketów.

## Brakujące elementy względem tematu

1. **DevSecOps:** workflow, skany, OIDC, artefakt oraz promocja tego samego ZIP-a przez wszystkie buckety zostały uruchomione pomyślnie. Run `46292833476` zakończył joby build/scan, dev, stage i prod sukcesem; GitHub zarejestrował akceptacje stage i prod. W S3 obiekty trafiają pod unikalny klucz zawierający commit i ID uruchomienia.
2. **Test permission boundary:** `scripts/test-permission-boundary.ps1` pobiera bieżącą boundary z IAM i symuluje dodatkową politykę zezwalającą na `s3:DeleteObject`. Potwierdzony wynik dla `dev`, `stage`, `prod`: sama symulowana polityka zwraca `allowed`, a po dołączeniu boundary `implicitDeny`, `AllowedByPermissionsBoundary=False` — wszystkie trzy wyniki `OK`. Symulacja nie zmienia ról i nie kasuje obiektów. Wcześniejsza próba symulacji ról zwróciła `explicitDeny` bez informacji o boundary, dlatego test został odizolowany od SCP przez symulację custom policy z aktualnym dokumentem boundary.
3. **Zdalny stan Terraform:** obecny stan jest lokalny i pomijany przez Git. Do pracy zespołowej potrzebny jest zdalny backend z blokadą oraz kopią zapasową stanu.

## Monitoring AWS

Terraform tworzy wieloregionowy trail CloudTrail rejestrujący zdarzenia zarządzania read/write oraz walidujący integralność plików logów. Trail zapisuje je do prefiksu `cloudtrail/` istniejącego bucketa prod, ponieważ SCP konta blokuje tworzenie nowych bucketów. Używa klucza KMS prod. Zdarzenia danych S3 nie są włączone, więc odczyty i zapisy obiektów nie trafiają do tego traila.

CloudTrail wysyła zdarzenia zarządzania również do grupy CloudWatch Logs `/environment-control-center/audit-events` w `eu-north-1`. EventBridge kieruje do CloudWatch Logs:

- zmiany bezpieczeństwa bucketów każdego środowiska (polityka, public access block, wersjonowanie, szyfrowanie, ABAC i tagi);
- zmiany konfiguracji kluczy KMS (polityka, status, rotacja, tagi) i odmowy operacji kryptograficznych;
- zmiany konfiguracji trzech ról IAM oraz odmowy IAM są filtrowane z grupy CloudTrail audit-events. Reguły EventBridge dla S3 i KMS działają w `eu-north-1`. IAM jest globalny, a SCP blokuje tworzenie reguł i alarmów EventBridge w `us-east-1`, więc zdarzenia IAM są pobierane z wieloregionowego CloudTrail do `eu-north-1`.

Grupy logów mają 30-dniową retencję. Filtry metryk generują alarm po wykryciu zmiany konfiguracji lub odmowy dostępu. Każdy dashboard CloudWatch pokazuje metryki S3/KMS i IAM dla jednego środowiska. Alarmy są widoczne w AWS, ale nie wysyłają powiadomień e-mail — wymagałoby to skonfigurowania SNS i subskrypcji.

Monitoring generuje koszty CloudWatch Logs (ingestia i przechowywanie), metryk/alarmów oraz zajmuje przestrzeń bucketa prod. CloudTrail rejestruje tylko management events, bez kosztownych S3 data events. Przed długim utrzymywaniem projektu sprawdzaj AWS Cost Explorer; retencja grup logów wynosi 30 dni.

Do testu bez zmiany konfiguracji AWS służy `scripts/test-monitoring.ps1`. Bez `-Run` skrypt tylko wyświetla instrukcję. Z `-Run` publikuje syntetyczne punkty do tych samych 12 metryk co dashboardy/alarmy, czeka na stan `ALARM`, następnie publikuje zero w nowym okresie i sprawdza powrót do `OK`. Historyczny pik pozostaje na wykresach. Skrypt nie został uruchomiony podczas przygotowania zmian; wymagane jest `cloudwatch:PutMetricData`.

Weryfikacja po wdrożeniu: przejrzyj stan `terraform plan`, zastosuj konfigurację, a następnie sprawdź CloudTrail, grupy logów, alarmy i dashboardy w konsoli. Skrypt `scripts/test-kms-access.ps1` wykonuje odmowy dostępu do obcych kluczy, które powinny pojawić się w grupie `resource-events` i podnieść alarm po dostarczeniu zdarzeń. Celowa zmiana konfiguracji S3/KMS/IAM wywoła alarm zmiany; wykonuj ją wyłącznie jako kontrolowany test, a potem przywróć stan Terraformem.

## Koszt KMS

AWS podaje cenę 1 USD miesięcznie za customer-managed key, proporcjonalnie do czasu. Trzy klucze to około 3 USD miesięcznie za przechowywanie, przed opłatami za użycie poza bezpłatnym limitem. Rotacja może zwiększyć koszt. Sprawdź kredyty i rozliczenia konta AWS.

## Ograniczenie demonstracji

Rola `admin` jest zaufanym operatorem i ma szerokie uprawnienia. Próby izolacji wykonywane są w sesjach trzech środowiskowych ról. Administrator może nadal zarządzać rolami i politykami; rzeczywiste zespoły lub pipeline'y powinny otrzymywać wyłącznie rolę odpowiadającą ich środowisku.
