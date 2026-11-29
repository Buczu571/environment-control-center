# Environment Control Center

Projekt demonstracyjny do zarządzania środowiskami w AWS za pomocą Terraform.

## Aktualny zakres

Konfiguracja w `terraform/` zarządza po jednym bucketcie S3 dla środowisk `dev`, `stage` i `prod`. Każdy bucket ma włączone wersjonowanie oraz blokadę publicznego dostępu. Region to `eu-north-1`, a nazwy bucketów mają postać `environment-control-<środowisko>-t5-15-5712`.

Projekt zawiera konfigurację infrastruktury Terraform, lokalny panel statusu oraz skrypt prób izolacji ról. Podsumowanie zakresu i brakujących elementów znajduje się w [docs/PROJECT_STATUS.md](docs/PROJECT_STATUS.md).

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

Skrypt przyjmuje każdą rolę i sprawdza, czy widzi wyłącznie swój bucket. Nie zapisuje danych w S3.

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

Pipeline używa branchy `main` lub `master` jako źródła kodu. Branch `dev`/`stage`/`prod` nie jest mechanizmem zatwierdzania promocji — tę rolę pełnią osobne środowiska GitHub o nazwach `dev`, `stage`, `prod`, z ochroną ustawioną w GitHub Settings. Utworzone obecnie branche `dev`, `stage`, `prod` bazują na pustym commicie początkowym; projekt znajduje się na `master`.

Kolejne joby pobierają ten sam artefakt GitHub i publikują go pod kluczem `releases/<commit SHA>/<run-id>-<attempt>/application.zip` najpierw do bucketa dev, później stage, a na końcu prod. Każde uruchomienie ma własną ścieżkę, a S3 versioning chroni historię obiektów. Stage i prod powinny wymagać zatwierdzenia w ustawieniach środowisk GitHub. To promocja paczki źródłowej do bucketów S3; obecny backend panelu nadal jest lokalnym serwerem Pythona i pipeline nie wdraża go jako aplikacji działającej w AWS.

### Konfiguracja wymagana przed pierwszym wdrożeniem

Repozytorium publiczne `Buczu571/environment-control-center` istnieje. Kod projektu jest na `master`, natomiast domyślny `main` zawiera na razie tylko `.gitattributes`. Workflow obsługuje oba branche. Przed pierwszym wdrożeniem:

1. Skopiuj `terraform/terraform.tfvars.example` jako `terraform/terraform.tfvars`. Plik przykładowy zawiera nazwę i numeryczne ID tego repozytorium.
2. Wykonaj `terraform plan`, sprawdź zmianę trust policy trzech ról środowiskowych i utworzenie dostawcy GitHub OIDC, a następnie `terraform apply`. Jeśli organizacyjna SCP odmówi `iam:CreateOpenIDConnectProvider` albo aktualizacji trust policy, wymagana będzie zmiana SCP przez administratora organizacji.
3. W GitHub → Settings → Environments utwórz środowiska `dev`, `stage`, `prod`. Dla stage i prod ustaw wymaganych reviewerów.
4. W każdym środowisku ustaw zmienne (nie sekrety): `AWS_ROLE_ARN` (odpowiedni ARN z `terraform output environment_role_arns`), `AWS_REGION=eu-north-1` i `ARTIFACT_BUCKET` z nazwą odpowiadającego bucketa.
5. Push do `main` lub `master` uruchomi bramki budowania i skanowania. Publikacja danego środowiska jest pomijana, dopóki nie ustawisz w nim zmiennych `AWS_ROLE_ARN` i `ARTIFACT_BUCKET`. Stage i prod zatrzymają się do ręcznej akceptacji skonfigurowanej w GitHub.

Połączenie używa GitHub OIDC i nie wymaga długowiecznych kluczy AWS w GitHub. Trust jest ograniczony do repozytorium i nazw środowisk GitHub. OIDC i środowiska GitHub nie są jeszcze skonfigurowane, a ostatnie lokalne poprawki workflow nie zostały jeszcze wypchnięte. Dostępność wymaganych reviewerów dla prywatnego repozytorium zależy od planu GitHub; GitHub Free/Pro/Team udostępniają tę ochronę tylko repozytoriom publicznym.

## Stan Terraform

Plik `terraform/terraform.tfstate` opisuje zasoby śledzone przez Terraform. Jest lokalny i pomijany przez Git, więc nie należy usuwać go, jeśli chcesz dalej zarządzać tym samym kontem z tego katalogu. Nie publikuj go ani nie edytuj ręcznie. Dla współpracy na wielu komputerach skonfiguruj zdalny backend stanu z blokadą.
