# Environment Control Center

Projekt demonstracyjny do zarządzania środowiskami w AWS za pomocą Terraform.

## Aktualny zakres

Konfiguracja w `terraform/` zarządza po jednym bucketcie S3 dla środowisk `dev`, `stage` i `prod`. Każdy bucket ma włączone wersjonowanie oraz blokadę publicznego dostępu. Region to `eu-north-1`, a nazwy bucketów mają postać `environment-control-<środowisko>-t5-15-5712`.

Projekt zawiera konfigurację infrastruktury Terraform, lokalny panel statusu oraz testy izolacji, KMS i permission boundary. Stan projektu opisuje [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md), a kolejność pokazu znajduje się w [docs/DEMO_GUIDE.md](docs/DEMO_GUIDE.md).

## Wymagania

- Terraform `>= 1.6.0`
- AWS CLI skonfigurowane z profilem `dev-profile`
- Uprawnienia do odczytu i konfiguracji bucketów S3 w regionie `eu-north-1`

Nazwy bucketów S3 są globalnie unikalne. Obecne buckety zostały utworzone ręcznie i należy je zaimportować do stanu Terraform przed użyciem `terraform plan` lub `terraform apply`.

## Uruchomienie infrastruktury

W PowerShell:

```powershell
cd terraform
terraform init
terraform validate
terraform plan
```

Plan pokazuje proponowane zmiany i nie tworzy zasobów. Po sprawdzeniu planu można wdrożyć infrastrukturę poleceniem `terraform apply`.

Do usunięcia zasobów zarządzanych przez ten stan służy `terraform destroy`. Przed zatwierdzeniem sprawdź plan wyświetlony przez Terraform.

## Lokalny panel statusu

Panel pokazuje dostępność trzech bucketów, stan wersjonowania, izolację ABAC i blokadę publicznego dostępu. Wykonuje wyłącznie odczyty i działa lokalnie.

Wymaga Pythona 3 oraz AWS CLI skonfigurowanego z profilem `dev-profile`.

```powershell
python backend/server.py
```

Następnie otwórz `http://127.0.0.1:8000`. Backend korzysta z profilu `dev-profile` i regionu `eu-north-1`. Możesz je zmienić zmiennymi środowiskowymi `AWS_PROFILE` oraz `AWS_REGION`. Zatrzymaj serwer skrótem `Ctrl+C`.

## Izolacja uprawnień

Terraform tworzy trzy role IAM z tagami `Environment=dev|stage|prod`, wspólną permission boundary oraz polityką S3 opartą na tagu środowiska. ABAC jest włączone dla każdego bucketa S3.

Po wdrożeniu ról wykonaj w PowerShellu z katalogu głównego projektu:

```powershell
.\scripts\test-isolation.ps1
```

Skrypt przyjmuje każdą rolę i sprawdza dostęp do bucketów przez `head-bucket`. Następnie znajduje obiekt wydania pod `releases/` we własnym buckecie i wywołuje `head-object` dla tego samego klucza w trzech bucketach. Własny obiekt powinien być dostępny, a pozostałe powinny zwrócić odmowę. `head-object` sprawdza uprawnienie `s3:GetObject` bez pobierania treści obiektu. Skrypt nie zapisuje ani nie usuwa danych S3. Jeśli nie ma artefaktu pod `releases/`, test obiektów jest pominięty.

Test permission boundary uruchom osobnym poleceniem:

```powershell
.\scripts\test-permission-boundary.ps1
```

Test pobiera aktualną permission boundary przypiętą do roli i używa IAM Policy Simulator. Najpierw symuluje dodatkową politykę zezwalającą na `s3:DeleteObject`, a następnie sprawdza, czy ta sama polityka jest ograniczana przez permission boundary. Symulacja nie dodaje polityki do roli i nie wykonuje kasowania. Profil AWS potrzebuje `iam:GetRole`, `iam:GetPolicy`, `iam:GetPolicyVersion` oraz `iam:SimulateCustomPolicy`.

Testy KMS oraz domyślnego szyfrowania bucketów uruchom poleceniem:

```powershell
.\scripts\test-kms-access.ps1
```

## Monitoring AWS

Terraform konfiguruje wieloregionowy CloudTrail dla zdarzeń zarządzania, reguły EventBridge dla zmian konfiguracji S3/KMS/IAM, metryki i alarmy CloudWatch oraz dashboard dla każdego środowiska. Ponieważ organizacyjna SCP blokuje `s3:CreateBucket`, CloudTrail używa istniejącego bucketa `environment-control-prod-t5-15-5712` i osobnego prefiksu `cloudtrail/`. Nie są rejestrowane zdarzenia danych S3 (np. odczyty i zapisy obiektów).

Po `terraform apply` dashboardy znajdziesz w CloudWatch → Dashboards pod nazwami `environment-control-center-dev`, `environment-control-center-stage` i `environment-control-center-prod`. Alarmy sygnalizują wykryte zmiany lub odmowy dostępu; nie wysyłają e-maili, dopóki nie skonfigurujesz własnego powiadomienia SNS. Szczegóły zdarzeń są w grupach logów `/environment-control-center/<środowisko>/resource-events` i `/environment-control-center/audit-events` w `eu-north-1`. Grupa audit-events zawiera management events, w tym globalne IAM.

Logi CloudTrail trafiają do `s3://environment-control-prod-t5-15-5712/cloudtrail/` i są szyfrowane kluczem KMS prod. Retencja grup logów CloudWatch wynosi 30 dni. CloudTrail może dostarczyć zdarzenie z opóźnieniem; testy i ocenę alarmu wykonuj po chwili, sprawdzając log grupy i stan alarmu. Infrastruktura monitoringu jest opisana w `terraform/monitoring.tf`.

Test alarmów i dashboardów:

```powershell
# Tylko instrukcja, bez wywołań AWS
.\scripts\test-monitoring.ps1

# Publikuje syntetyczne metryki i sprawdza alarmy
.\scripts\test-monitoring.ps1 -Run
```

Test z `-Run` wysyła wartość `1` do 12 metryk dashboardów, czeka na stan `ALARM`, a potem wysyła `0` w kolejnym okresie, żeby alarmy wróciły do `OK`. Nie zmienia konfiguracji S3, KMS, IAM ani CloudTrail. Syntetyczny pik zostanie w historii wykresów, bo CloudWatch nie pozwala usunąć pojedynczych punktów metryki. Wymaga uprawnienia `cloudwatch:PutMetricData` dla namespace `EnvironmentControlCenter/Security`.

## Pipeline DevSecOps

Workflow `.github/workflows/devsecops.yml` uruchamia się po pushu do `main` lub `master` albo ręcznie. Bramki sprawdzają format i poprawność Terraform, składnię Pythona oraz skanują repozytorium Trivy pod kątem podatności, sekretów i błędnej konfiguracji o wysokiej lub krytycznej wadze. Po przejściu bramek skrypt `scripts/build-artifact.py` tworzy jeden ZIP aplikacji i jego SHA-256.

Pipeline używa `master` jako źródłowej gałęzi kodu. Branche `dev`/`stage`/`prod` nie sterują akceptacją promocji — robią to osobne środowiska GitHub o tych samych nazwach. Repozytorium ma `master` jako domyślną gałąź, żeby workflow z `workflow_dispatch` był dostępny z Actions.

Kolejne joby pobierają ten sam artefakt GitHub i publikują go pod kluczem `releases/<commit SHA>/<run-id>-<attempt>/application.zip` najpierw do bucketa dev, później stage, a na końcu prod. Każde uruchomienie ma własną ścieżkę, a S3 versioning chroni historię obiektów. Stage i prod mają wymagane akceptacje. Run `46292833476` przeszedł wszystkie cztery joby. To promocja paczki źródłowej do bucketów S3; obecny backend panelu nadal jest lokalnym serwerem Pythona i pipeline nie wdraża go jako aplikacji działającej w AWS.

### Konfiguracja wymagana przed pierwszym wdrożeniem

Repozytorium publiczne `Buczu571/environment-control-center` i OIDC są skonfigurowane. Wartości ról/bucketów są zapisane w GitHub Environments, a workflow przechodzi pełną promocję. Przy odtworzeniu konfiguracji:

1. Skopiuj `terraform/terraform.tfvars.example` jako `terraform/terraform.tfvars`. Plik przykładowy zawiera nazwę i numeryczne ID tego repozytorium.
2. Dostawca GitHub OIDC i trust policy trzech ról środowiskowych zostały wdrożone przez Terraform. Dla nowego konta sprawdź plan przed zastosowaniem; organizacyjna SCP może odmówić `iam:CreateOpenIDConnectProvider` albo aktualizacji trust policy.
3. W GitHub → Settings → Environments utwórz środowiska `dev`, `stage`, `prod`. Dla stage i prod ustaw wymaganych reviewerów.
4. W każdym środowisku ustaw zmienne (nie sekrety): `AWS_ROLE_ARN` (odpowiedni ARN z `terraform output environment_role_arns`), `AWS_REGION=eu-north-1` i `ARTIFACT_BUCKET` z nazwą odpowiadającego bucketa.
5. Push do `master` uruchamia bramki budowania i skanowania. Potem workflow publikuje artefakt po sprawdzeniu zmiennych środowiska. Stage i prod czekają na akceptację ustawioną w GitHub.

Połączenie używa GitHub OIDC i nie wymaga długowiecznych kluczy AWS w GitHub. Trust jest ograniczony do repozytorium i nazw środowisk GitHub. Zmienne `AWS_ROLE_ARN` i `ARTIFACT_BUCKET` są weryfikowane już po przypisaniu runnera do środowiska, bo zmienne poziomu Environment nie są dostępne na wcześniejszym etapie oceny warunku joba. GitHub Environments i zatwierdzenia są skonfigurowane dla publicznego repozytorium.

## Stan Terraform

Plik `terraform/terraform.tfstate` opisuje zasoby śledzone przez Terraform. Jest lokalny i pomijany przez Git, więc nie należy usuwać go, jeśli chcesz dalej zarządzać tym samym kontem z tego katalogu. Nie publikuj go ani nie edytuj ręcznie. Dla współpracy na wielu komputerach skonfiguruj zdalny backend stanu z blokadą.
